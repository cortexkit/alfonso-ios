import SubcFed

package enum PhoneDialPolicy {
    // Relay joins have taken 5.5 seconds on 4G; the 3-second default cut later attempts short.
    package static let live = FedDialPolicy(relayConnect: .seconds(10))
}
