package com.glow.signin;

import android.app.Activity;
import android.os.CancellationSignal;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;

import androidx.credentials.ClearCredentialStateRequest;
import androidx.credentials.Credential;
import androidx.credentials.CredentialManager;
import androidx.credentials.CredentialManagerCallback;
import androidx.credentials.CustomCredential;
import androidx.credentials.GetCredentialRequest;
import androidx.credentials.GetCredentialResponse;
import androidx.credentials.exceptions.ClearCredentialException;
import androidx.credentials.exceptions.GetCredentialCancellationException;
import androidx.credentials.exceptions.GetCredentialException;
import androidx.credentials.exceptions.GetCredentialInterruptedException;
import androidx.credentials.exceptions.NoCredentialException;

import com.google.android.libraries.identity.googleid.GetSignInWithGoogleOption;
import com.google.android.libraries.identity.googleid.GoogleIdTokenCredential;

import java.util.concurrent.Executor;

// Sign in with Google for the GLOW Android app (Android Credential Manager: the system's account chooser).
// The Lua side (src/glow_signin.cpp) calls signIn / signOut with a request id; the answer goes back through
// glowSigninResult(id, ok, data), which the C++ side queues and delivers to the Lua callback on the main thread
// (the extension's Update). data = the Google ID token (ok = 1) or a reason (ok = 0):
//   cancelled, no_credential, offline, error.
// The ID token is never written to the log.
public class GlowSignin {
    private static final String TAG = "GlowSignin";

    // implemented in src/glow_signin.cpp
    public static native void glowSigninResult(int id, int ok, String data);

    private final Activity activity;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final Executor mainExecutor = new Executor() {
        @Override
        public void execute(Runnable command) {
            main.post(command);
        }
    };
    private CredentialManager manager;

    public GlowSignin(Activity activity) {
        this.activity = activity;
    }

    private CredentialManager manager() {
        if (manager == null) {
            manager = CredentialManager.create(activity);
        }
        return manager;
    }

    private static void answer(int id, boolean ok, String data) {
        glowSigninResult(id, ok ? 1 : 0, data == null ? "" : data);
    }

    // serverClientId: the WEB OAuth client of the Firebase project (its ID token is what Firebase accepts).
    // nonce: optional (empty = none).
    public void signIn(final int id, final String serverClientId, final String nonce) {
        activity.runOnUiThread(new Runnable() {
            @Override
            public void run() {
                try {
                    GetSignInWithGoogleOption.Builder option = new GetSignInWithGoogleOption.Builder(serverClientId);
                    if (nonce != null && !nonce.isEmpty()) {
                        option.setNonce(nonce);
                    }
                    GetCredentialRequest request = new GetCredentialRequest.Builder()
                            .addCredentialOption(option.build())
                            .build();
                    manager().getCredentialAsync(activity, request, new CancellationSignal(), mainExecutor,
                            new CredentialManagerCallback<GetCredentialResponse, GetCredentialException>() {
                                @Override
                                public void onResult(GetCredentialResponse response) {
                                    onCredential(id, response.getCredential());
                                }

                                @Override
                                public void onError(GetCredentialException e) {
                                    // the message of Google's error (for example "[28444] Developer console is not set up correctly")
                                    // carries no token: it is what `adb logcat -s GlowSignin` shows when the setup is wrong
                                    Log.w(TAG, "sign-in failed: " + e.getClass().getSimpleName() + " (" + e.getType() + "): " + e.getErrorMessage());
                                    answer(id, false, reasonOf(e));
                                }
                            });
                } catch (Throwable t) {
                    Log.w(TAG, "sign-in could not start: " + t.getClass().getName());
                    answer(id, false, "error");
                }
            }
        });
    }

    private void onCredential(int id, Credential credential) {
        try {
            if (credential instanceof CustomCredential) {
                String type = credential.getType();
                if (GoogleIdTokenCredential.TYPE_GOOGLE_ID_TOKEN_CREDENTIAL.equals(type)
                        || GoogleIdTokenCredential.TYPE_GOOGLE_ID_TOKEN_SIWG_CREDENTIAL.equals(type)) {
                    GoogleIdTokenCredential google = GoogleIdTokenCredential.createFrom(credential.getData());
                    String token = google.getIdToken();
                    if (token != null && !token.isEmpty()) {
                        answer(id, true, token);
                        return;
                    }
                }
            }
            Log.w(TAG, "unexpected credential: " + (credential == null ? "null" : credential.getType()));
        } catch (Exception e) {
            Log.w(TAG, "the Google credential could not be read: " + e.getClass().getSimpleName());
        }
        answer(id, false, "error");
    }

    private static String reasonOf(GetCredentialException e) {
        CharSequence raw = e.getErrorMessage();
        String message = raw == null ? "" : raw.toString().toLowerCase(java.util.Locale.ROOT);
        if (e instanceof GetCredentialCancellationException) {
            // Closing the chooser is "activity is cancelled by the user": silent in the game. A wrong setup (the app's package and
            // signing key are not registered as an Android OAuth client of the project) can also arrive as a cancellation
            // ("[16] Account reauth failed"): that one must not be silent.
            if (message.contains("[16]") || message.contains("reauth")) {
                return "error";
            }
            return "cancelled";
        }
        if (e instanceof NoCredentialException) {
            return "no_credential"; // no account offered: none on the phone, or the project does not know this app (28444)
        }
        if (e instanceof GetCredentialInterruptedException) {
            return "offline"; // "retry may succeed": the game says "no connection, try again later"
        }
        if (message.contains("network")) {
            return "offline";
        }
        return "error";
    }

    // Forgets which account the phone offered last time (the next sign-in asks again).
    public void signOut(final int id) {
        activity.runOnUiThread(new Runnable() {
            @Override
            public void run() {
                try {
                    manager().clearCredentialStateAsync(new ClearCredentialStateRequest(), new CancellationSignal(), mainExecutor,
                            new CredentialManagerCallback<Void, ClearCredentialException>() {
                                @Override
                                public void onResult(Void unused) {
                                    answer(id, true, "");
                                }

                                @Override
                                public void onError(ClearCredentialException e) {
                                    Log.w(TAG, "sign-out failed: " + e.getClass().getSimpleName());
                                    answer(id, false, "error");
                                }
                            });
                } catch (Throwable t) {
                    Log.w(TAG, "sign-out could not start: " + t.getClass().getName());
                    answer(id, false, "error");
                }
            }
        });
    }
}
