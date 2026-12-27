# Alfonso for iOS

> [!WARNING]
> **Alpha.** Alfonso for iOS is in early development and is not yet released for general use.
> Breaking changes will happen between versions, including changes to its settings,
> stored data and interfaces. Pin an exact version if you depend on it.

Alfonso is the iPhone app for CortexKit. A Fonso is a long-lived AI partner that runs on your own computer, whether it uses macOS, Linux or Windows. From your phone, you can chat with your Fonsos, read their boards, follow rooms and answer requests. When a Fonso needs a decision, you get an end-to-end encrypted notification.

The app connects to each paired computer over an encrypted SubcFed session (Noise IK). It connects directly when the network allows and uses the CortexKit relay otherwise.

## Repository map

| Directory | Role |
|---|---|
| `Alfonso/Wire/`, `Alfonso/Fed/` | The `ManagementClient` seam every surface calls, its live SubcFed conformer, fixtures and the dial ladder. |
| `Alfonso/Asks/`, `Alfonso/Boards/` | Asks, their detail screen, and each Fonso's board. |
| `Alfonso/Projects/` | The fleet model, which reads what waits on the user, and the conversation screen. |
| `Alfonso/Elicitations/` | Consent cards from the executive module and from Cingulate. |
| `Alfonso/Chat/` | Conversation transcript, live display lane, composer and attachments. |
| `Alfonso/Home/`, `Alfonso/Avatar/` | The home screen: one Fonso per page, with its board and chat, and the avatar dock. |
| `Alfonso/Rooms/` | Rooms: the list, one room's transcript and posting. |
| `Alfonso/Permissions/` | The permissions page: standing grants across the paired computer's modules, and revoking them. |
| `Alfonso/Fleet/` | The Fonso directory, joined from identity and residence reads. |
| `Alfonso/Live/` | The live-update pipeline and in-app toasts. |
| `Alfonso/Enrollment/`, `Alfonso/Pairing/`, `Alfonso/Push/` | Account enrollment, token renewal, the pairing gate, push keys, routing and deep links. |
| `AlfonsoNotificationService/` | The notification extension that opens sealed push payloads. |
| `AlfonsoTests/` | The Swift Testing suite and its pinned producer fixtures. |
| `scripts/` | Test, simulator, mutation, release and landing tooling. |

See the [architecture](docs/architecture.md) for how the parts fit and the rules they keep.

## Build and test

You need macOS with Xcode (GitHub's runs use Xcode 27.3) and an iOS simulator runtime, plus [`xcodegen`](https://github.com/yonaskolb/XcodeGen). The Xcode project is generated from `project.yml`. The transport SDK is a local Swift package, so a checkout of [cortexkit/subconscious](https://github.com/cortexkit/subconscious) must sit beside this one, and Swift Package Manager fetches the other packages. With those in place, build for the simulator:

```sh
xcodegen generate
xcodebuild build -project Alfonso.xcodeproj -scheme Alfonso \
  -sdk iphonesimulator -configuration Debug \
  -destination 'generic/platform=iOS Simulator'
```

Or open `Alfonso.xcodeproj` and run the `Alfonso` scheme. The app starts at its sign-in page and shows your Fonsos once a computer is paired.

Run the full suite on a claimed pool simulator:

```sh
scripts/run-suite.sh
```

On an isolated computer, set `ALFONSO_SIM_POOL=0` to use an available iPhone simulator without claiming a pool slot.

The tests read recorded replies of the CortexKit services from `AlfonsoTests/Fixtures/`. [Testing](docs/testing.md) says where they come from, how the simulator pool works and what GitHub runs.

## Documentation

- `docs/`: architecture, contracts and operator guides, starting with the [architecture](docs/architecture.md).
- [Testing](docs/testing.md) and [releasing to TestFlight](docs/releasing.md).
- [CONTRIBUTING.md](CONTRIBUTING.md): the gate, commits, landing on `main`, and where code goes.
- [SECURITY.md](SECURITY.md): private reporting and the app's threat model.

## License

[MIT](LICENSE). The licenses of the packages in the app are in `Alfonso/Resources/THIRD-PARTY-NOTICES.md`, which the app also shows under Settings.
