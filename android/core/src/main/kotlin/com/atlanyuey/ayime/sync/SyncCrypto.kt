package com.atlanyuey.ayime.sync

import java.math.BigInteger
import java.net.URI
import java.net.URLDecoder
import java.net.URLEncoder
import java.nio.ByteBuffer
import java.security.AlgorithmParameters
import java.security.KeyFactory
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.interfaces.ECPrivateKey
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPrivateKeySpec
import java.security.spec.ECPublicKeySpec
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyAgreement
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** What docs/SYNC.md asks for: HKDF-SHA256, AES-256-GCM and ECDH on P-256. */
object SyncCrypto {
    private val PAIR_SALT = "AY-IME pair v1".toByteArray()
    private val SESSION_INFO = "AY-IME session v1".toByteArray()
    private val MEMBER_SALT = "AY-IME member v1".toByteArray()
    private val source = SecureRandom()

    fun random(count: Int): ByteArray = ByteArray(count).also(source::nextBytes)
    fun base64(data: ByteArray): String = Base64.getEncoder().encodeToString(data)
    fun unbase64(text: String?): ByteArray? = text?.let { runCatching { Base64.getDecoder().decode(it) }.getOrNull() }
    fun sha256(data: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").digest(data)
    fun hex(data: ByteArray): String = data.joinToString("") { "%02x".format(it.toInt() and 0xff) }

    fun hmac(key: ByteArray, data: ByteArray): ByteArray =
        Mac.getInstance("HmacSHA256").run {
            init(SecretKeySpec(key, "HmacSHA256"))
            doFinal(data)
        }

    fun hkdf(secret: ByteArray, salt: ByteArray, info: ByteArray, length: Int): ByteArray {
        val key = hmac(salt, secret)
        var out = ByteArray(0)
        var last = ByteArray(0)
        var n = 1
        while (out.size < length) {
            last = hmac(key, last + info + (n++).toByte())
            out += last
        }
        return out.copyOf(length)
    }

    fun encrypt(plain: ByteArray, key: ByteArray, nonce: ByteArray): ByteArray = gcm(Cipher.ENCRYPT_MODE, key, nonce).doFinal(plain)

    /** null: not what was written with this key. */
    fun decrypt(sealed: ByteArray, key: ByteArray, nonce: ByteArray): ByteArray? =
        if (sealed.size < 16) null else runCatching { gcm(Cipher.DECRYPT_MODE, key, nonce).doFinal(sealed) }.getOrNull()

    private fun gcm(mode: Int, key: ByteArray, nonce: ByteArray): Cipher =
        Cipher.getInstance("AES/GCM/NoPadding").apply { init(mode, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce)) }

    /** Of one frame: its number in this direction. */
    fun frameNonce(counter: Long): ByteArray = ByteBuffer.allocate(12).putInt(0).putLong(counter).array()

    // ---- keys

    private val curve: ECParameterSpec by lazy {
        AlgorithmParameters.getInstance("EC").run {
            init(ECGenParameterSpec("secp256r1"))
            getParameterSpec(ECParameterSpec::class.java)
        }
    }

    private fun fixed(n: BigInteger): ByteArray = n.toByteArray().let { b -> ByteArray(maxOf(0, 32 - b.size)) + b.takeLast(32) }

    /** The key pair of a device. [stored]: the private number, 32 bytes. */
    class Identity(val stored: ByteArray, val publicKey: String)

    fun newIdentity(): Identity {
        val pair: KeyPair = KeyPairGenerator.getInstance("EC").run {
            initialize(ECGenParameterSpec("secp256r1"), source)
            generateKeyPair()
        }
        val point = (pair.public as ECPublicKey).w
        return Identity(fixed((pair.private as ECPrivateKey).s), base64(byteArrayOf(4) + fixed(point.affineX) + fixed(point.affineY)))
    }

    /** Key shared by two devices of the group that know each other's public key. */
    fun memberKey(mine: ByteArray, me: String, peer: Member): ByteArray? = runCatching {
        val point = unbase64(peer.key)?.takeIf { it.size == 65 && it[0].toInt() == 4 } ?: return null
        val x = BigInteger(1, point.copyOfRange(1, 33))
        val y = BigInteger(1, point.copyOfRange(33, 65))
        if (!isOnCurve(x, y)) return null
        val factory = KeyFactory.getInstance("EC")
        val theirs = factory.generatePublic(ECPublicKeySpec(ECPoint(x, y), curve))
        val own = factory.generatePrivate(ECPrivateKeySpec(BigInteger(1, mine), curve))
        val secret = KeyAgreement.getInstance("ECDH").run {
            init(own)
            doPhase(theirs, true)
            generateSecret()
        }
        val ids = listOf(me, peer.id).sorted().joinToString("|")
        hkdf(sha256(secret), MEMBER_SALT, ids.toByteArray(), 32)
    }.getOrNull()

    private fun isOnCurve(x: BigInteger, y: BigInteger): Boolean {
        val p = (curve.curve.field as java.security.spec.ECFieldFp).p
        if (x >= p || y >= p) return false
        return y.modPow(BigInteger.TWO, p) == (x.modPow(BigInteger.valueOf(3), p) + curve.curve.a * x + curve.curve.b).mod(p)
    }

    /** Long-term key shared with one device, derived from the one-time pairing secret. */
    fun deviceKey(secret: ByteArray, shownBy: String, scannedBy: String): ByteArray = hkdf(secret, PAIR_SALT, "$shownBy|$scannedBy".toByteArray(), 32)

    /** A device of the group vouches for another one to a third, with the key that the two of them share. */
    fun introduction(member: Member, joined: Long, key: ByteArray): ByteArray = hmac(key, member.introduced(joined))

    fun isIntroduction(mac: ByteArray, member: Member, joined: Long, key: ByteArray): Boolean =
        joined in 1 until 1_000_000_000_000_000 && MessageDigest.isEqual(mac, introduction(member, joined, key))

    /** The same text has the same id on every device. */
    fun clipId(text: String): String = hex(sha256(text.toByteArray()).copyOf(8))

    /** Per connection: client→server and server→client. */
    fun sessionKeys(key: ByteArray, clientNonce: ByteArray, serverNonce: ByteArray): Pair<ByteArray, ByteArray> {
        val k = hkdf(key, clientNonce + serverNonce, SESSION_INFO, 64)
        return k.copyOf(32) to k.copyOfRange(32, 64)
    }
}

/** `ayime://pair?v=1&id=…&n=…&sn=…&a=…&p=…&s=…` from the QR code on another device. */
class PairingLink private constructor(
    val peerId: String, val kind: String, val name: String, val serviceName: String, val addresses: List<String>, val port: Int, val secret: ByteArray,
) {
    companion object {
        fun parse(text: String): PairingLink? {
            val uri = runCatching { URI(text.trim()) }.getOrNull() ?: return null
            if (!uri.scheme.equals("ayime", true) || !uri.host.equals("pair", true)) return null
            val q = uri.rawQuery.orEmpty().split('&').associate { part ->
                part.substringBefore('=') to runCatching { URLDecoder.decode(part.substringAfter('=', "").replace("+", "%2B"), "UTF-8") }.getOrDefault("")
            }
            val id = q["id"]?.takeIf(Member::isValidId) ?: return null
            val port = q["p"]?.toIntOrNull()?.takeIf { it in 1..65535 } ?: return null
            val secret = runCatching { Base64.getUrlDecoder().decode(q["s"].orEmpty().trimEnd('=')) }.getOrNull()
            if (q["v"] != "1" || secret?.size != 32) return null
            val kind = q["k"]?.takeIf { it == "phone" || it == "pad" } ?: "pc"
            val name = q["n"].orEmpty().trim().ifEmpty { if (kind == "pc") "电脑" else "手机" }
            return PairingLink(
                id, kind, cut(name, 160).take(40), cut(q["sn"].orEmpty(), 63),
                q["a"].orEmpty().split(',').filter(LocalNetwork::isIPv4).take(8), port, secret,
            )
        }

        /** What this device shows for another one to scan. */
        fun url(id: String, name: String, kind: String, addresses: List<String>, port: Int, secret: ByteArray): String {
            val s = Base64.getUrlEncoder().withoutPadding().encodeToString(secret)
            val n = URLEncoder.encode(name, "UTF-8").replace("+", "%20")
            return "ayime://pair?v=1&id=$id&k=$kind&n=$n&sn=$id&a=${addresses.joinToString(",")}&p=$port&s=$s"
        }
    }
}
