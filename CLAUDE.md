# BaekAR

Read [AGENTS.md](AGENTS.md): commands, rules and where things are. [README.md](README.md) has the API and conventions, [docs/roadmap.md](docs/roadmap.md) the plan.

BaekAR began as Sungwook Baek's master's thesis (Yonsei CS, 2012): marker tracking, hand interaction, and real application windows as 3D planes. The thesis PDF is at the repository root. The engine is now pure Swift.

- Pull requests only when the owner asks.
- Add an entry to the README progress log for each milestone. Do not downscale proof images or videos.
- First launch of `dist/BaekAR.app` asks for the camera. Start it with `open`, or macOS asks on behalf of the terminal. Reset with `tccutil reset Camera com.baekar.engine`.
