fn main() {
    cxx_build::bridge("src/lib.rs")
        .file("src/host.cc")
        .include("include")
        .std("c++20")
        .compile("alkemio_cpp_bridge_cxx");

    println!("cargo:rerun-if-changed=src/lib.rs");
    println!("cargo:rerun-if-changed=src/host.cc");
    println!("cargo:rerun-if-changed=include/alkemio_cpp_bridge_host.h");
}
