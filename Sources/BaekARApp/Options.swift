import Foundation

struct UsageError: Error, CustomStringConvertible { var description: String }

/// Command line of the demo, the same on every system.
struct Options {
    enum Input: Equatable {
        case camera(Int?)
        case simulation
        case replay(String)
    }

    static let usage = """
    Usage: BaekARApp [options]

      --marker IMAGE       marker image (JPEG or PNG); repeat for several markers
      --simulate           synthetic camera looking at the markers; no camera needed
      --replay DIR         play a recording: BaekAR, TUM RGB-D, EuRoC or a
                           folder of images (see docs/dataset-format.md)
      --camera N           camera number (macOS; default: the system's choice)
      --record DIR         save the input frames as a dataset
      --content IMAGE      show an image on the first marker
      --window [TEXT]      show a live window on the first marker, chosen by app or
                           title; without TEXT the choices are listed (macOS)
      --hand-model FILE    find a hand with this model (see README, "Hands") instead
                           of Apple Vision; pinch to drag
      --no-hand            no hand tracking (macOS)
      --head               point with your head, through AirPods or other headphones
                           with motion sensors; pinch to drag (macOS)
      --headless           no window; needs --simulate or --replay (always on Linux)
      --frames N           stop after N frames
      --screenshot PNG     save the last frame as drawn
      --help               show this text

    Without --marker the marker is assets/marker/baekar.png.

    """

    var input = Input.camera(nil)
    var markers: [String] = []
    var record: String?
    var content: String?
    /// "" lists the windows.
    var window: String?
    var hand = true
    var handModel: String?
    var head = false
    var headless = false
    var frames: Int?
    var screenshot: String?
    var help = false

    init(_ arguments: [String]) throws {
        var rest = arguments[...]
        func value(_ option: String) throws -> String {
            guard let v = rest.first, !v.hasPrefix("--") else { throw UsageError(description: "\(option) needs a value") }
            rest.removeFirst()
            return v
        }
        func number(_ option: String, atLeast low: Int) throws -> Int {
            let text = try value(option)
            guard let n = Int(text), n >= low else { throw UsageError(description: "\(option) \(text): expected a whole number of at least \(low)") }
            return n
        }
        func setInput(_ new: Input, _ option: String) throws {
            guard input == .camera(nil) else { throw UsageError(description: "\(option): only one of --camera, --simulate and --replay can be used") }
            input = new
        }
        while let option = rest.popFirst() {
            switch option {
            case "--marker": markers.append(try value(option))
            case "--simulate": try setInput(.simulation, option)
            case "--replay": try setInput(.replay(try value(option)), option)
            case "--camera": try setInput(.camera(try number(option, atLeast: 0)), option)
            case "--record": record = try value(option)
            case "--content": content = try value(option)
            case "--window": window = (try? value(option)) ?? ""
            case "--hand-model": handModel = try value(option)
            case "--no-hand": hand = false
            case "--head": head = true
            case "--headless": headless = true
            case "--frames": frames = try number(option, atLeast: 1)
            case "--screenshot": screenshot = try value(option)
            case "--help", "-h": help = true
            default: throw UsageError(description: "unknown option \(option)")
            }
        }
        #if !os(macOS)
        headless = true
        if head { throw UsageError(description: "--head needs macOS") }
        if window != nil { throw UsageError(description: "--window needs macOS; use --content IMAGE") }
        #endif
        if handModel != nil, !hand { throw UsageError(description: "--hand-model and --no-hand cannot be combined") }
        if window != nil, content != nil { throw UsageError(description: "--window and --content cannot be combined") }
        if headless, !help, case .camera = input { throw UsageError(description: "without a window, --simulate or --replay DIR is needed") }
        if markers.isEmpty { markers = [Self.defaultMarker] }
    }

    /// Next to the app bundle's executable, else in the checkout.
    private static var defaultMarker: String {
        Bundle.main.path(forResource: "baekar", ofType: "png") ?? "assets/marker/baekar.png"
    }
}
