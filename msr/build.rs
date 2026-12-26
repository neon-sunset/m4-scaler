use std::{env, path::PathBuf, process::Command};

fn main() {
    let out = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    let target = env::var("TARGET").unwrap();
    assert_eq!(
        target, "aarch64-apple-darwin",
        "requires Apple Silicon macOS"
    );
    println!("cargo:rerun-if-changed=msr.m");
    println!("cargo:rerun-if-changed=msr.h");
    let object = out.join("msr.o");
    assert!(
        Command::new("xcrun")
            .args([
                "clang",
                "-arch",
                "arm64",
                "-fobjc-arc",
                "-O3",
                "-c",
                "msr.m",
                "-o"
            ])
            .arg(&object)
            .status()
            .unwrap()
            .success()
    );
    assert!(
        Command::new("xcrun")
            .args(["ar", "rcs"])
            .arg(out.join("libmsr.a"))
            .arg(object)
            .status()
            .unwrap()
            .success()
    );
    println!("cargo:rustc-link-search=native={}", out.display());
    println!("cargo:rustc-link-lib=static=msr");
    println!("cargo:rustc-link-lib=framework=Foundation");
    println!("cargo:rustc-link-lib=framework=IOSurface");
    println!("cargo:rustc-link-lib=objc");
}
