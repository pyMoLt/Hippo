# Helpers

`phonon-coreml-export` converts an installed Phonon voice model into a Core ML bundle for the Neural Engine. The build script
puts it into the app, so nobody needs Rust to use the voice.

It is the `export_coreml` example of [gradium-ai/xn-ptts](https://github.com/gradium-ai/xn-ptts) v0.9.0 (MIT OR Apache-2.0),
built for arm64 with:

```bash
RUSTFLAGS="-C target-cpu=apple-m1" cargo build --release -p ptts --example export_coreml
strip target/release/examples/export_coreml
```

Always set `RUSTFLAGS` like this: the repository builds for the Mac it runs on, and a helper built on an M4 or newer
uses instructions that crash on M1 to M3.
