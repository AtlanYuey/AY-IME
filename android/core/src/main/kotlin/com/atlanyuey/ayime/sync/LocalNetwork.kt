package com.atlanyuey.ayime.sync

import java.net.Inet4Address
import java.net.NetworkInterface

/** The networks this device is on, to explain why another one does not answer. */
object LocalNetwork {
    data class Address(val network: String, val ip: Int, val mask: Int) {
        /** Wi-Fi, a cable or the personal hotspot; not cellular and not a VPN. */
        val isLocal: Boolean get() = LOCAL.any(network::startsWith)
        val isTunnel: Boolean get() = TUNNEL.any(network::startsWith)
        val text: String get() = text(ip)
        operator fun contains(other: Int): Boolean = ip and mask == other and mask
    }

    private val LOCAL = listOf("wlan", "swlan", "ap", "eth", "en", "bridge", "br", "p2p", "bt-pan", "rndis", "usb")
    private val TUNNEL = listOf("tun", "utun", "ppp", "ipsec", "wg")

    fun addresses(): List<Address> = runCatching {
        NetworkInterface.getNetworkInterfaces().toList().filter { it.isUp && !it.isLoopback }.flatMap { network ->
            network.interfaceAddresses.mapNotNull { a ->
                val ip = (a.address as? Inet4Address)?.takeIf { !it.isLinkLocalAddress } ?: return@mapNotNull null
                val bits = a.networkPrefixLength.toInt().coerceIn(0, 32)
                Address(network.name, ip.address.fold(0) { n, b -> n shl 8 or (b.toInt() and 0xff) }, if (bits == 0) 0 else -1 shl (32 - bits))
            }
        }
    }.getOrDefault(emptyList())

    /** Those that other devices can connect to, as the member list wants them. */
    fun own(): List<String> = addresses().filter { it.isLocal }.map { it.text }.distinct().take(8)

    fun text(ip: Int): String = listOf(24, 16, 8, 0).joinToString(".") { (ip ushr it and 0xff).toString() }

    fun isIPv4(s: String): Boolean {
        val parts = s.split('.')
        return parts.size == 4 && parts.all { p ->
            p.length in 1..3 && p.all { it in '0'..'9' } && !(p.length > 1 && p[0] == '0') && p.toInt() < 256
        }
    }

    fun parse(text: String): Int? = if (isIPv4(text)) text.split('.').fold(0) { n, p -> n shl 8 or p.toInt() } else null

    /** Private, link-local or shared address space: the only ones that may connect. */
    fun isPrivate(ip: Int): Boolean {
        val a = ip ushr 24
        val b = ip ushr 16 and 0xff
        return a == 10 || a == 127 || (a == 172 && b in 16..31) || (a == 192 && b == 168) || (a == 169 && b == 254) || (a == 100 && b in 64..127)
    }

    /** Why a device with these addresses could not be reached, and what to do. */
    fun advice(computer: List<String>, here: List<Address> = addresses()): String {
        val local = here.filter { it.isLocal }
        val own = local.firstOrNull() ?: return "这台设备没有连接 Wi-Fi。请连接到电脑所在的网络，然后重试。"
        val near = computer.mapNotNull(::parse).firstOrNull { ip -> local.any { ip in it } }
        if (near != null) {
            return "电脑（${text(near)}）和这台设备在同一个网络里，但没有回应。\n\n" +
                "请在电脑上打开月影输入法的「设置 → 同步」，如果出现防火墙提示，点「允许」。" +
                "使用访客网络，或者路由器打开了「AP 隔离」时，设备之间不能互相连接，请换一个 Wi-Fi。" +
                if (here.any { it.isTunnel }) "也可以先关闭这台设备上的 VPN 再试。" else ""
        }
        val list = if (computer.isEmpty()) "没有连接局域网" else "是 " + computer.joinToString("、")
        return "这台设备和电脑不在同一个网络里：\n这台设备是 ${own.text}，电脑$list。\n\n请把这台设备连接到电脑所在的任何一个网络，然后重试。"
    }
}
