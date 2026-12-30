// Native targets share MIR. The platform selects target-specific modules
// before symbol resolution, so no host OS definitions leak into cross builds.
use std.str
use std.sys

pub const NATIVE_NONE: i64 = 0
pub const NATIVE_LINUX_X64: i64 = 1
pub const NATIVE_LINUX_ARM64: i64 = 2
pub const NATIVE_MAC_ARM64: i64 = 3
pub const NATIVE_WINDOWS_X64: i64 = 4

pub const NATIVE_MAC_X64: i64 = 5
pub const NATIVE_WINDOWS_ARM64: i64 = 6
pub const NATIVE_WEB: i64 = 7

pub fn native_host() -> i64 {
    let arch = sys.arch()
    let os = sys.os()
    if str.eq(arch, "x86_64") {
        if str.eq(os, "linux") { return NATIVE_LINUX_X64 }
        if str.eq(os, "windows") { return NATIVE_WINDOWS_X64 }
        if str.eq(os, "macos") { return NATIVE_MAC_X64 }
    } else if str.eq(arch, "aarch64") || str.eq(arch, "arm64") {
        if str.eq(os, "linux") { return NATIVE_LINUX_ARM64 }
        if str.eq(os, "macos") { return NATIVE_MAC_ARM64 }
        if str.eq(os, "windows") { return NATIVE_WINDOWS_ARM64 }
    }
    NATIVE_NONE
}

pub fn native_target(triple: str) -> i64 {
    if str.eq(triple, "web") { return NATIVE_WEB }
    if str.eq(triple, "x86_64-apple-darwin") { return NATIVE_MAC_X64 }
    if str.eq(triple, "aarch64-pc-windows-gnu") || str.eq(triple, "aarch64-pc-windows-msvc") { return NATIVE_WINDOWS_ARM64 }
    if str.eq(triple, "native") { return native_host() }
    if str.eq(triple, "x86_64-unknown-linux-gnu") || str.eq(triple, "x86_64-unknown-linux-musl") { return NATIVE_LINUX_X64 }
    if str.eq(triple, "aarch64-unknown-linux-gnu") || str.eq(triple, "aarch64-unknown-linux-musl") { return NATIVE_LINUX_ARM64 }
    if str.eq(triple, "aarch64-apple-darwin") { return NATIVE_MAC_ARM64 }
    if str.eq(triple, "x86_64-pc-windows-gnu") || str.eq(triple, "x86_64-pc-windows-msvc") { return NATIVE_WINDOWS_X64 }
    NATIVE_NONE
}

pub fn target_label(target: i64) -> str {
    if target == NATIVE_LINUX_X64 { return "linux-x64" }
    if target == NATIVE_LINUX_ARM64 { return "linux-arm64" }
    if target == NATIVE_MAC_ARM64 { return "macos-arm64" }
    if target == NATIVE_WINDOWS_X64 { return "windows-x64" }
    if target == NATIVE_MAC_X64 { return "macos-x64" }
    if target == NATIVE_WINDOWS_ARM64 { return "windows-arm64" }
    if target == NATIVE_WEB { return "web" }
    "unknown"
}

pub fn target_windows(target: i64) -> bool {
    target == NATIVE_WINDOWS_X64 || target == NATIVE_WINDOWS_ARM64
}

pub fn target_mac(target: i64) -> bool {
    target == NATIVE_MAC_X64 || target == NATIVE_MAC_ARM64
}

pub fn platform_module(target: i64, key: str) -> str {
    if target == NATIVE_WEB {
        if str.eq(key, "std.rt_os") || str.eq(key, "std.rt_fs_sys_time") { return "std.rt_web" }
        if str.eq(key, "std.rt_sqlite_pager") { return "std.rt_web" }
        if str.eq(key, "std.rt_ui_platform") { return "std.rt_ui_web" }
        if str.eq(key, "std.rt_ui_ssr") { return "std.rt_ui_browser" }
    }
    if str.eq(key, "std.rt_arch") {
        if target == NATIVE_WEB { return "std.rt_arch_wasm" }
        if target == NATIVE_MAC_ARM64 || target == NATIVE_WINDOWS_ARM64 || target == NATIVE_LINUX_ARM64 { return "std.rt_arch_arm64" }
        return "std.rt_arch_x64"
    }
    if str.eq(key, "std.rt_ui_host") {
        if target_mac(target) { return "std.rt_ui_appkit" }
        return "std.rt_ui_gtk"
    }
    if str.eq(key, "std.rt_os") {
        if target_windows(target) { return "std.rt_windows" }
        if target_mac(target) { return "std.rt_darwin" }
        return "std.rt_linux"
    }
    if str.eq(key, "std.rt_linux_abi") {
        if target == NATIVE_LINUX_ARM64 { return "std.rt_linux_arm64" }
        return "std.rt_linux_x64"
    }
    if str.eq(key, "std.rt_net_os") {
        if target_windows(target) { return "std.rt_net_windows" }
        if target_mac(target) { return "std.rt_net_darwin" }
        return "std.rt_net_linux"
    }
    if str.eq(key, "std.rt_fs_sys_time") {
        if target_windows(target) { return "std.rt_windows_fs" }
        if target_mac(target) { return "std.rt_darwin_fs" }
    }
    str.concat(key, "")
}
