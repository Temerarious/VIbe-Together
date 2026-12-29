//! The plugin finds VIbe's phone functions in the running program, so this program exports stand-ins.
fn main() {
    for name in ["VIbe_phone_give", "VIbe_phone_hold", "VIbe_phone_painted", "VIbe_phone_view_ask", "VIbe_phone_view_read"] {
        println!("cargo:rustc-link-arg-bins=/EXPORT:{name}");
    }
}
