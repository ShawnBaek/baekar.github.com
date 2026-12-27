# The C++ engine

The 2012 thesis code, ported to macOS in 2026. It stays as the baseline for comparisons until the Swift app has been verified on a Mac.

```sh
# macOS: Homebrew's `opencv` is OpenCV 5, which removed the C API the 2012 code uses
brew install cmake opencv@4 glfw glm freeglut assimp
# Linux
sudo apt-get install cmake libopencv-dev libglfw3-dev freeglut3-dev libglm-dev libassimp-dev

cmake -S . -B build -DCMAKE_BUILD_TYPE=Release && cmake --build build --parallel
ctest --test-dir build
open -n build/BaekAR.app --args --simulate-marker yejin.jpg --simulate-marker fish.jpg
```

- If every macOS program stops with `Library not loaded` or `Symbol not found`, Homebrew's deprecated `opencv@4` does not match its own dependencies. Build OpenCV 4.14.0 as the `cpp-macos` job in `.github/workflows/build.yml` does and pass `-DOpenCV_DIR`.
- `build/BaekAR --help` lists the options.
- `build/baekar_eval markers` runs the same benchmark as `baekar-eval markers` in Swift.
- Only the C++ engine has these: Core ML and ONNX models (`baekar_eval model`), TUM RGB-D and EuRoC readers, `.X` meshes, HandyAR.
- Architecture: [architecture/README.md](architecture/README.md). Provenance of the 2012 code: [../legacy/README.md](../legacy/README.md).
