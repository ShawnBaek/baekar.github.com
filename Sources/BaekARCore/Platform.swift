// The C math library. The engine does not use Foundation, which on Android and
// in static Linux builds is several times larger than the engine. It also
// compiles as Embedded Swift (scripts/build_native.sh), which needs no Swift
// runtime library at all; there the functions are declared by hand.
#if hasFeature(Embedded)
@_extern(c) func sin(_ x: Double) -> Double
@_extern(c) func cos(_ x: Double) -> Double
@_extern(c) func atan2(_ y: Double, _ x: Double) -> Double
@_extern(c) func log(_ x: Double) -> Double
@_extern(c) func log2(_ x: Double) -> Double
@_extern(c) func pow(_ x: Double, _ y: Double) -> Double
@_extern(c) func hypot(_ x: Double, _ y: Double) -> Double
#elseif canImport(Darwin)
@_exported import Darwin
#elseif canImport(Android)
@_exported import Android
#elseif canImport(Musl)
@_exported import Musl
#elseif canImport(Glibc)
@_exported import Glibc
#endif
