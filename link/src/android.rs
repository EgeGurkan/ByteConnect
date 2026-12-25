//! Android tells only its own apps which name servers the network has. For that iroh needs the app.
use jni::{objects::GlobalRef, sys::jint, JNIEnv, JavaVM};
use std::ffi::c_void;

fn application(env: &mut JNIEnv) -> jni::errors::Result<GlobalRef> {
    let app = env
        .call_static_method("android/app/ActivityThread", "currentApplication", "()Landroid/app/Application;", &[])?
        .l()?;
    env.new_global_ref(app)
}

/// The app loads this library itself, after it has started.
#[no_mangle]
pub extern "system" fn JNI_OnLoad(vm: JavaVM, _: *mut c_void) -> jint {
    if let Ok(mut env) = vm.get_env() {
        match application(&mut env) {
            Ok(app) if !app.as_obj().is_null() => {
                unsafe { iroh::dns::install_android_jni_context(vm.get_java_vm_pointer().cast(), app.as_obj().as_raw().cast()) };
                // Needed for as long as the process lives.
                std::mem::forget(app);
            }
            // Without it iroh asks public name servers.
            _ => {
                env.exception_clear().ok();
            }
        }
    }
    jni::sys::JNI_VERSION_1_6
}
