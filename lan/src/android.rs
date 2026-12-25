//! Called by `LanVpnService`. Android itself creates the adapter and hands it over as a file.
use jni::{
    objects::{JClass, JString},
    sys::{jint, jstring},
    JNIEnv,
};

fn reply(env: &mut JNIEnv, r: anyhow::Result<String>) -> jstring {
    let text = r.unwrap_or_else(|e| format!("! {e}"));
    env.new_string(text).map_or(std::ptr::null_mut(), |s| s.into_raw())
}

#[no_mangle]
pub extern "system" fn Java_com_carriez_flutter_1hbb_LanNative_start(mut env: JNIEnv, _: JClass, settings: JString) -> jstring {
    let r = (|| {
        let text: String = env.get_string(&settings)?.into();
        let rooms: crate::Rooms = serde_json::from_str(&text)?;
        crate::set(&rooms.rooms);
        Ok(String::new())
    })();
    reply(&mut env, r)
}

/// All rooms use the one file. `!` means that none does yet, `~` that some do.
#[no_mangle]
pub extern "system" fn Java_com_carriez_flutter_1hbb_LanNative_attach(mut env: JNIEnv, _: JClass, fd: jint) -> jstring {
    let r = crate::runtime()
        .block_on(easytier::instance::factory::attach_mobile_tun_fd(crate::manager(), fd, None))
        .map(|c| match c.instance_ids.len() {
            0 if fd > 0 => "! not ready".into(),
            n if fd > 0 && n < crate::count() => "~".into(),
            _ => String::new(),
        });
    reply(&mut env, r)
}

#[no_mangle]
pub extern "system" fn Java_com_carriez_flutter_1hbb_LanNative_status(mut env: JNIEnv, _: JClass) -> jstring {
    let r = serde_json::to_string(&crate::status()).map_err(Into::into);
    reply(&mut env, r)
}

#[no_mangle]
pub extern "system" fn Java_com_carriez_flutter_1hbb_LanNative_stop(_: JNIEnv, _: JClass) {
    crate::stop();
}