# The demo

Somebody who has no computer with CortexKit yet can look around first. **Look around first** on the first page opens the app's own pages with one invented computer and three invented Fonsos. A line above every page says that it's a demo, and its **Leave** button ends it. A paired phone never offers it.

## How it works

- **The world is a folder of recorded answers** (`demo-world/alfonso/`, format in `demo-world/README.md`). It holds what the invented computer answers to each call, what happens as time passes, and what comes of something that the person does. The iPhone and Android play the same folder.
- **`DemoWorld` loads and checks the folder, and `DemoComputer` plays it.** `DemoComputer` is one more `ManagementClient`, so every page reads and writes as it does with a real computer. No page knows that it stands in a demo.
- **`DemoSession` makes an app of its own around it:** another `AppEnvironment` on other `AppStores`. Everything that a person writes there lies in a temporary folder, and the keychain is one in memory. Leaving the demo takes the pages down first, then removes the folder. If iOS ends the app before that, the next start removes it.

## What it never does

- It opens no connection, asks for no permission of iOS and uses none of the phone's keys. `AppStores.reachesOutside` is false in it, and whatever would leave the app or ask iOS for something looks at that first: links, calls, dictation, photos, alerts, icons of websites, the phone's keys.
- It never shows anything that the phone keeps, and leaves nothing behind.

`DemoEntranceTests` and `DemoWorldPagesTests` check both, and also that no page of the demo says that something failed. When you add something that reaches outside the app, ask `AppStores.current.reachesOutside` before it.

## Changing the world

Edit `demo-world/make-world.py` and run it; the files in `demo-world/alfonso/` are never edited by hand. The world is shared, so a change goes to the Android app as well.
