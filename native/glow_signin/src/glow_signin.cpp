// Native extension GlowSignin: Sign in with Google for the Android app (Android Credential Manager).
//
// Lua module `glow_signin` (registered on Android only; elsewhere the extension registers nothing, so the global does
// not exist and the game stays a guest game):
//   glow_signin.sign_in(server_client_id, nonce_or_nil, function(self, ok, id_token_or_reason) end)
//       reasons: cancelled, no_credential, offline, error
//   glow_signin.sign_out(function(self, ok) end)
//
// The Java side (src/java/com/glow/signin/GlowSignin.java) answers from a system callback thread with
// glowSigninResult(id, ok, data); the answers wait in a queue under a mutex and are delivered to the Lua callbacks on the
// main thread, in the extension's Update (the pattern of the official Defold extensions: extension-iap, extension-admob).

#define EXTENSION_NAME GlowSignin
#define LIB_NAME "GlowSignin"
#define MODULE_NAME "glow_signin"

#define DLIB_LOG_DOMAIN LIB_NAME
#include <dmsdk/sdk.h>

#if defined(DM_PLATFORM_ANDROID)

#include <dmsdk/dlib/android.h>
#include <jni.h>
#include <assert.h>
#include <stdlib.h>
#include <string.h>

namespace dmGlowSignin {

struct Pending
{
    int                         m_Id;
    dmScript::LuaCallbackInfo*  m_Callback;
};

struct Answer
{
    int   m_Id;
    int   m_Ok;
    char* m_Data;
};

static dmArray<Pending>  g_Pending;      // main thread only
static dmArray<Answer>   g_Answers;      // filled by the Java callback thread, emptied in Update
static dmMutex::HMutex   g_Mutex = 0;
static bool              g_Accept = false;
static int               g_NextId = 1;

static jobject           g_Java = 0;
static jmethodID         g_SignIn = 0;
static jmethodID         g_SignOut = 0;

static void FreeAnswers(dmArray<Answer>& answers)
{
    for (uint32_t i = 0; i != answers.Size(); ++i)
    {
        if (answers[i].m_Data)
        {
            free(answers[i].m_Data);
            answers[i].m_Data = 0;
        }
    }
}

static void AddAnswer(int id, int ok, const char* data)
{
    Answer a;
    a.m_Id = id;
    a.m_Ok = ok;
    a.m_Data = strdup(data ? data : "");

    DM_MUTEX_SCOPED_LOCK(g_Mutex);
    if (!g_Accept)
    {
        free(a.m_Data);
        return;
    }
    if (g_Answers.Full())
    {
        g_Answers.OffsetCapacity(4);
    }
    g_Answers.Push(a);
}

static void AddPending(int id, dmScript::LuaCallbackInfo* callback)
{
    Pending p;
    p.m_Id = id;
    p.m_Callback = callback;
    if (g_Pending.Full())
    {
        g_Pending.OffsetCapacity(4);
    }
    g_Pending.Push(p);
}

// Calls the Java method; on a JNI failure the Lua callback still gets an answer ("error").
static void CallJava(int id, jmethodID method, const char* clientId, const char* nonce, bool withArgs)
{
    dmAndroid::ThreadAttacher threadAttacher;
    JNIEnv* env = threadAttacher.GetEnv();
    if (withArgs)
    {
        jstring jclient = env->NewStringUTF(clientId ? clientId : "");
        jstring jnonce = env->NewStringUTF(nonce ? nonce : "");
        env->CallVoidMethod(g_Java, method, (jint)id, jclient, jnonce);
        env->DeleteLocalRef(jclient);
        env->DeleteLocalRef(jnonce);
    }
    else
    {
        env->CallVoidMethod(g_Java, method, (jint)id);
    }
    if (env->ExceptionCheck())
    {
        env->ExceptionClear();
        dmLogError("glow_signin: the Java call failed");
        AddAnswer(id, 0, "error");
    }
}

static int SignIn(lua_State* L)
{
    DM_LUA_STACK_CHECK(L, 0);
    const char* clientId = luaL_checkstring(L, 1);
    const char* nonce = lua_isstring(L, 2) ? lua_tostring(L, 2) : "";
    if (lua_type(L, 3) != LUA_TFUNCTION)
    {
        return DM_LUA_ERROR("glow_signin.sign_in: a callback function is expected as the third argument");
    }
    if (!g_Java)
    {
        return DM_LUA_ERROR("glow_signin is not ready");
    }
    int id = g_NextId++;
    AddPending(id, dmScript::CreateCallback(L, 3));
    CallJava(id, g_SignIn, clientId, nonce, true);
    return 0;
}

static int SignOut(lua_State* L)
{
    DM_LUA_STACK_CHECK(L, 0);
    if (lua_type(L, 1) != LUA_TFUNCTION)
    {
        return DM_LUA_ERROR("glow_signin.sign_out: a callback function is expected");
    }
    if (!g_Java)
    {
        return DM_LUA_ERROR("glow_signin is not ready");
    }
    int id = g_NextId++;
    AddPending(id, dmScript::CreateCallback(L, 1));
    CallJava(id, g_SignOut, 0, 0, false);
    return 0;
}

static const luaL_reg Module_methods[] =
{
    {"sign_in", SignIn},
    {"sign_out", SignOut},
    {0, 0}
};

static void LuaInit(lua_State* L)
{
    int top = lua_gettop(L);
    luaL_register(L, MODULE_NAME, Module_methods);
    lua_pop(L, 1);
    assert(top == lua_gettop(L));
}

static void Deliver(Pending& pending, const Answer& answer)
{
    dmScript::LuaCallbackInfo* callback = pending.m_Callback;
    if (dmScript::IsCallbackValid(callback))
    {
        lua_State* L = dmScript::GetCallbackLuaContext(callback);
        int top = lua_gettop(L);
        if (dmScript::SetupCallback(callback))
        {
            lua_pushboolean(L, answer.m_Ok != 0);
            lua_pushstring(L, answer.m_Data ? answer.m_Data : "");
            dmScript::PCall(L, 3, 0); // self, ok, data
            dmScript::TeardownCallback(callback);
        }
        assert(top == lua_gettop(L));
    }
    dmScript::DestroyCallback(callback);
}

static dmExtension::Result Initialize(dmExtension::Params* params)
{
    LuaInit(params->m_L);

    if (!g_Mutex)
    {
        // kept until the process ends: a system callback may still come after Finalize
        g_Mutex = dmMutex::New();
    }
    {
        DM_MUTEX_SCOPED_LOCK(g_Mutex);
        g_Accept = true;
    }

    dmAndroid::ThreadAttacher threadAttacher;
    JNIEnv* env = threadAttacher.GetEnv();
    jclass cls = dmAndroid::LoadClass(env, "com.glow.signin.GlowSignin");
    if (!cls)
    {
        dmLogError("glow_signin: the Java class com.glow.signin.GlowSignin was not found");
        return dmExtension::RESULT_OK;
    }
    g_SignIn = env->GetMethodID(cls, "signIn", "(ILjava/lang/String;Ljava/lang/String;)V");
    g_SignOut = env->GetMethodID(cls, "signOut", "(I)V");
    jmethodID constructor = env->GetMethodID(cls, "<init>", "(Landroid/app/Activity;)V");
    if (!g_SignIn || !g_SignOut || !constructor)
    {
        env->ExceptionClear();
        dmLogError("glow_signin: the Java class does not have the expected methods");
        return dmExtension::RESULT_OK;
    }
    jobject local = env->NewObject(cls, constructor, threadAttacher.GetActivity()->clazz);
    g_Java = env->NewGlobalRef(local);
    env->DeleteLocalRef(local);
    return dmExtension::RESULT_OK;
}

static dmExtension::Result Update(dmExtension::Params* params)
{
    dmArray<Answer> answers;
    {
        DM_MUTEX_SCOPED_LOCK(g_Mutex);
        if (g_Answers.Empty())
        {
            return dmExtension::RESULT_OK;
        }
        answers.Swap(g_Answers);
    }
    for (uint32_t i = 0; i != answers.Size(); ++i)
    {
        for (uint32_t j = 0; j != g_Pending.Size(); ++j)
        {
            if (g_Pending[j].m_Id == answers[i].m_Id)
            {
                Pending pending = g_Pending[j];
                g_Pending.EraseSwap(j);
                Deliver(pending, answers[i]);
                break;
            }
        }
    }
    FreeAnswers(answers);
    return dmExtension::RESULT_OK;
}

static dmExtension::Result Finalize(dmExtension::Params* params)
{
    dmArray<Answer> left;
    {
        DM_MUTEX_SCOPED_LOCK(g_Mutex);
        g_Accept = false;
        left.Swap(g_Answers);
    }
    FreeAnswers(left);
    for (uint32_t i = 0; i != g_Pending.Size(); ++i)
    {
        dmScript::DestroyCallback(g_Pending[i].m_Callback);
    }
    g_Pending.SetSize(0);
    if (g_Java)
    {
        dmAndroid::ThreadAttacher threadAttacher;
        JNIEnv* env = threadAttacher.GetEnv();
        env->DeleteGlobalRef(g_Java);
        g_Java = 0;
    }
    return dmExtension::RESULT_OK;
}

} // namespace dmGlowSignin

// called by GlowSignin.java from the thread of the system callback
extern "C" JNIEXPORT void JNICALL Java_com_glow_signin_GlowSignin_glowSigninResult(JNIEnv* env, jclass cls, jint id, jint ok, jstring jdata)
{
    const char* data = jdata ? env->GetStringUTFChars(jdata, 0) : 0;
    dmGlowSignin::AddAnswer((int)id, (int)ok, data);
    if (data)
    {
        env->ReleaseStringUTFChars(jdata, data);
    }
}

DM_DECLARE_EXTENSION(EXTENSION_NAME, LIB_NAME, 0, 0, dmGlowSignin::Initialize, dmGlowSignin::Update, 0, dmGlowSignin::Finalize)

#else

// Not Android: nothing is registered, `glow_signin` does not exist and the game does not offer Google sign-in.
static dmExtension::Result InitializeGlowSignin(dmExtension::Params* params)
{
    return dmExtension::RESULT_OK;
}

static dmExtension::Result FinalizeGlowSignin(dmExtension::Params* params)
{
    return dmExtension::RESULT_OK;
}

DM_DECLARE_EXTENSION(EXTENSION_NAME, LIB_NAME, 0, 0, InitializeGlowSignin, 0, 0, FinalizeGlowSignin)

#endif
