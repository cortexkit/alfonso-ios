# Catalog on iPhone and iPad

Open the Alfonso menu and choose **Catalog**, just after **Flows**. It brings together public packages and packages reported by paired computers. **All** includes every kind; the other filters are **Plugins**, **Skills**, **Flows**, **Personas**, **Memory packs**, and **Abilities**. Memory packs include base, agent, and project profiles, as well as profiles that don't report a role. Search runs on the device within the selected filter; the phone doesn't send what you type to the catalog service or to a paired computer.

## Published packages and installed versions

A public listing can supply a title. Each installed version can also supply its own title, independently of the listing and the other installed versions. When a source supplies no usable title, Catalog uses the package's literal slug, with its scope, rather than inventing a title. The latest published version is not necessarily the version selected, ready, or in use on any computer. Open a package to see those facts separately for each computer that reports them. If a computer doesn't answer, the screen doesn't treat that as proof that a package isn't installed or in use there.

An outside-publisher warning describes the public listing. A verified seal applies only to the exact installed version a computer reports as verified. Neither a public title nor a publisher's scope earns a seal.

## Review an installation or update

On the package page, tap **Review installation…** or **Review update…**. Check the computer, the version and the publisher of each package, including any dependencies. The review shows what each flow can read and change. For an update, **Compare files** shows what changed when the computer can provide a comparison, and **Used by** names the Fonsos that use what is updated. A long list shows the first twelve and a button for the rest.

An update can give a flow more access than it has now. The review then begins with what is new, and **Allow more access for** that flow is a tick of its own. **Update** works once every such flow has its tick. The ticks belong to this one review: checking again starts without them. An update can't be approved if a flow would lose its saved data, if nobody could check what changes, or if it asks for something the app can't describe.

Browsing and opening a review don't install anything. To proceed, tap **Install** or **Update** and confirm on your device. If the reply is lost, return to the package and tap **Check status**. This checks the original request without sending another one.

A review can ask which Fonsos may use a plugin. **What you allow** then shows what your ticks allow on all your computers. The button changes to **Install with Face ID** or **Update with Face ID**, or names this phone's own check, and one check signs all of it. A ticked Fonso with "Only on" and a computer's name below it may use the plugin on that computer alone. The phone sends nothing until you've verified it's you, and canceling leaves the review as it was. If the permissions change in the meantime, the review shows the new ones and needs another tap. If not everything comes from CortexKit, the computer then asks once more.

### Add a key

If the review offers **Add key**, check **Save on** and **Requested by** first. When two flows request the same service together, one key can serve both. Enter the key or choose the requested file, then confirm **Save** on your device. For a service that needs a browser sign-in, finish on the computer instead.

Saving a key doesn't install the package or grant new access. Flows that already have approval to use the key can start using it. Cancelling installation doesn't remove the key.

If the reply is lost, tap **Check status**. This checks the original save without sending the key again. If you're back on the review, tap **See whether the key was saved** to see the result. If the phone still can't confirm it, check **Sign-ins & keys** on the named computer before trying to add another key.

## Open MCP directory

Under **Plugins**, the open directory is offered only when the app has read a profile set to **Computer-savvy** or **Hacker**. It starts off each time you open Catalog and is fetched only when you turn it on. Its listings are separate from packages and aren't reviewed by CortexKit. Viewing a listing doesn't connect to the service, load its icon, or sign you in. Returning from a listing keeps the directory open; switching it off, leaving the Plugins filter, losing eligibility, or leaving Catalog clears it.

## Project

Open the agent's **Details** and choose **Project** under **Team**. The page shows the project's folders and members. It reads the kind and memory pack from the paired computer that hosts the agent. A project can name a pack even if the computer doesn't have it installed.

Before you confirm a change, check which pack the project will use:

- **Use the default** follows the project kind. If changing the kind would leave the project without a default, the phone warns that it will stop saving new memories. If the computer can't check the effect, the phone says so.
- **Choosing a pack by name** keeps that choice when the project kind changes, even if it's the same pack the default would select today.

Changing packs doesn't delete existing memories. Nightly upkeep skips memories in categories the new pack doesn't have. The number shown in the review counts those memories, not how many are hidden from search.
