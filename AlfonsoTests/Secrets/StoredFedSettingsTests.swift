import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The one suite whose children may read or write the stored fed settings.
///
/// Each test binds its own preferences suite, so settings and pairing reads
/// never reach the real App Group or another test's temporary values. Machine
/// IDs still use app-only defaults; this serialized parent keeps their save and
/// restore from racing between tests.
///
/// That includes suites that only reach the entry indirectly.
/// `AccountClient.complete` reads the account pin and records it, and the
/// signing-key helpers read and write the same entry, so tests calling them
/// belong here as well as tests calling `FedSettings.load()` or `save()`.
///
/// Saving the paired computer list also prunes the push sender keys, and
/// recording a machine ID writes them, both in a Keychain item the app shares
/// with its notification extension. Every test here runs with a sender key
/// store of its own bound in place of that item (`isolatedSenderKeys`), since
/// those writes are reached from inside settings loads a test can't pass a
/// store to.
/// Shared preferences are also bound to an isolated suite for each test;
/// neither reads nor writes reach the real App Group. Machine IDs remain in
/// app-only defaults, saved and restored while this parent runs serially.
@Suite("stored fed settings", .serialized, .isolatedSenderKeys)
enum StoredFedSettingsTests {}
