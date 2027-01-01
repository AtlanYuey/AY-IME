package com.atlanyuey.ayime.cloud

import android.accounts.Account
import android.content.Context
import android.content.Intent
import com.atlanyuey.ayime.sync.CloudProblem
import com.atlanyuey.ayime.sync.GoogleDrive
import com.atlanyuey.ayime.sync.PhoneGoogle
import com.google.android.gms.auth.api.identity.AuthorizationRequest
import com.google.android.gms.auth.api.identity.AuthorizationResult
import com.google.android.gms.auth.api.identity.ClearTokenRequest
import com.google.android.gms.auth.api.identity.Identity
import com.google.android.gms.auth.api.identity.RevokeAccessRequest
import com.google.android.gms.common.api.ApiException
import com.google.android.gms.common.api.CommonStatusCodes
import com.google.android.gms.common.api.Scope
import kotlinx.coroutines.tasks.await

/**
 * Signing in with the Google services of the phone, the only way that Google still offers on Android. Google knows
 * the app by its package name and signature, both registered in its console; nothing of that is in the app.
 */
class Google(private val context: Context) : PhoneGoogle {
    private val client by lazy { Identity.getAuthorizationClient(context) }
    private val scopes = listOf(Scope(GoogleDrive.SCOPE))

    /** Begins with the choice of an account: the answer has the window to open. */
    suspend fun choose(): AuthorizationResult = guarded {
        client.authorize(AuthorizationRequest.builder().setRequestedScopes(scopes).setPrompt(AuthorizationRequest.Prompt.SELECT_ACCOUNT).build()).await()
    }

    /** What that window answered: a token. */
    suspend fun chosen(answer: Intent?): String = guarded { token(client.getAuthorizationResultFromIntent(answer ?: throw CloudProblem("denied"))) }

    fun token(result: AuthorizationResult): String {
        if (GoogleDrive.SCOPE !in result.grantedScopes) throw CloudProblem("scope")
        return result.accessToken ?: throw CloudProblem("auth")
    }

    override suspend fun token(email: String, rejected: String): String = guarded {
        if (rejected.isNotEmpty()) client.clearToken(ClearTokenRequest.builder().setToken(rejected).build()).await()
        val result = client.authorize(AuthorizationRequest.builder().setRequestedScopes(scopes).setAccount(account(email)).build()).await()
        if (result.hasResolution()) throw CloudProblem("auth")   // taken back, or the account left the phone
        token(result)
    }

    override suspend fun revoke(email: String) {
        guarded { client.revokeAccess(RevokeAccessRequest.builder().setScopes(scopes).setAccount(account(email)).build()).await() }
    }

    private fun account(email: String) = Account(email, "com.google")

    private suspend fun <T> guarded(work: suspend () -> T): T = try {
        work()
    } catch (e: ApiException) {
        throw CloudProblem(
            when (e.statusCode) {
                CommonStatusCodes.DEVELOPER_ERROR -> "client"   // this signature is not registered
                CommonStatusCodes.CANCELED -> if ("28444" in e.message.orEmpty()) "client" else "denied"
                CommonStatusCodes.NETWORK_ERROR -> "offline"
                CommonStatusCodes.TIMEOUT -> "timeout"
                CommonStatusCodes.SIGN_IN_REQUIRED, CommonStatusCodes.INVALID_ACCOUNT, CommonStatusCodes.RESOLUTION_REQUIRED -> "auth"
                CommonStatusCodes.API_NOT_CONNECTED -> "play"
                else -> "google"
            },
        )
    }
}
