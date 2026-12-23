# Super Drop: what only you can check

Everything below was proven between copies of the Windows app on one PC. **Nothing was ever run between this PC and a real Mac**, and no real second PC, real Bluetooth link or real Wi-Fi join was tried. This page is the first try, in order.

## Part 1. The first try with your Mac

You need: this Windows PC and one Mac, both on the same Wi-Fi or the same cable, both with the newest Super Explorer.

**On the Windows PC**
1. Open Super Explorer. Press **Ctrl+Shift+R** (or Go ▸ Super Drop). A tab opens with this PC in the middle.
2. Windows may ask about the firewall. Press **Allow**, and tick **Private networks**; also tick **Public networks** if this PC's network is set to Public. If you press Cancel, nothing will find this PC (see "If they do not see each other").
3. Look at the bar at the bottom of the map: the choice of who can see this PC. It should say "Everyone here". If it says "Nobody" (Super Drop hides itself on a Public network until you say so), press it and choose "Everyone here".

**On the Mac**
4. Open Super Explorer and press **⇧⌘R** (Go ▸ Super Drop).
5. macOS may ask whether Super Explorer can find devices on your local network. Press **Allow**.

**What you should see (within about ten seconds)**
- On the Windows PC: a computer with the Mac's name and the word "Mac".
- On the Mac: a computer with this PC's name and "Windows".
- Each computer has a small picture. The same computer must have the **same picture on both screens**.

**Send a file from Windows to the Mac**
6. On the Windows PC click the Mac's computer and press **Send files…**. Pick a small text file.
7. On the Mac a card appears with this PC's name, the file name and its size. Press **Accept**.
8. The file is in the Mac's Downloads folder with the same content. Open it. Also check you were not asked anything twice.

**Send a file from the Mac to Windows**
9. Do the same the other way. On Windows a card (or a Windows notification with Accept and Decline) appears. Accept. The file lands in the receive folder (Settings ▸ Super Drop shows which; Downloads by default). Right-click the file ▸ Properties: it should say it came from another computer ("Unblock") because Windows marks it as downloaded.

**Trust each other**
10. On one computer right-click the other ▸ **Trust computer with Super Drop…**. Both screens show **the same six digits**. If they match, press **They match** on both. Both should now show a green check. If the digits differ, press "They don't match": nobody is trusted, and that is correct. It must never trust on a mismatch.

If all of that works, steps 11 to 13 are quick extras.
11. **Cancel** a bigger transfer (a few hundred MB) in the middle on each side. Nothing should be left in the folder afterwards.
12. **Pull the cable or switch Wi-Fi off for 20 seconds** in the middle of a big transfer, then switch it back on. It should say "Paused", then continue by itself and finish, without asking again. Open the file; it must be whole.
13. Send a **folder with an odd name** from the Mac (a name with a colon, or a file called `CON`, or a name ending in a dot). On Windows it arrives with the name changed, and both sides say how many names changed.

## If they do not see each other

Try these in order. After each, wait ten seconds.
1. **Same network?** Both on the same Wi-Fi name or the same router. A guest Wi-Fi often stops computers talking to each other.
2. **Windows firewall.** Settings ▸ Windows Security ▸ Firewall & network protection ▸ Allow an app through firewall. Find **Super Explorer** and tick both Private and Public. If there are two entries or a "Block" one, remove them and open Super Explorer again so Windows asks again.
3. **Public network.** On the Windows PC, Settings ▸ Network & Internet ▸ your Wi-Fi ▸ set the network profile to **Private**. Or press the choice on the map that makes this PC visible on this network.
4. **Hidden.** The bar at the bottom of the map (or Settings ▸ Super Drop ▸ "Who can see this PC"): it must be "Everyone here" (or "Only computers I trust" if you already trust each other). "Nobody" hides it. The Mac has the same setting.
5. **The checklist.** On the map press **Don't see a computer?**: it names the first thing wrong (Super Drop running, firewall, network, VPN, visibility, found, versions) and has one button for it. A **VPN** can hide the local network: switch it off for the test.
6. **Mac permission.** System Settings ▸ Privacy & Security ▸ Local Network: Super Explorer must be on.
7. **Type the address.** On the Windows PC choose **Connect to a computer by address…** and type the Mac's address, for example `192.168.1.20` (Mac: System Settings ▸ Wi-Fi ▸ Details ▸ IP address). The default port is 45871; add it only if you changed it (`192.168.1.20:45871`). It tells you in words what went wrong. Do the same on the Mac with this PC's address (Settings ▸ Network on Windows, or `ipconfig` in a terminal).
8. **Different versions.** If one says "Needs an update", update the older one.

If two computers see each other only one way, the firewall of the side that is not seen is the usual cause.

## What to send back when it fails

Send two things: (1) **the first line of "Don't see a computer?" that is not ticked** (word for word, it names the step), and (2) the file **`superdrop.log`**. It is in the app's data folder, by default `%LocalAppData%\Super Explorer\superdrop.log` (type that into the Explorer address bar). It is written in the installed app too (the older `app.log` exists only in test runs). It holds times, the first 8 characters of computer IDs, the step ("start", "network", "connect", "answer", "sent", "received", "typed-retry", the engine's own lines) and the kind of an error. It never holds file names, paths, computer names, addresses, keys or passwords, and never grows past 1 MB (a full log starts again).

## Part 2. The other hand checks, most important first

1. **Real TLS between a Windows PC and a Mac** (Part 1 does it). Check also that a second Mac, or a PC with another Windows version, works.
2. **Resume across a real network break** against the Mac (Part 1 step 12), and resume after quitting either app in the middle.
3. **Receive while Super Explorer is closed.** Settings ▸ Super Drop ▸ "Receive files when Super Explorer is closed". Close the app, send a file from the Mac: a tray icon appears with the question, Accept works, the file arrives. Sign out and in: the tray icon returns by itself. Switch it off again: the tray icon leaves and Windows' Startup apps list no longer has it.
4. **The real Windows notification.** With the app minimised, a question shows a toast with Accept and Decline; pressing them works, and an arrival has **Show**. Not seen yet.
5. **Notification permission and Focus Assist.** With Focus Assist on, the question still waits on the map and in the tray.
6. **Windows firewall question** on a clean PC: it appears once, when Super Drop is first opened, and not before.
7. **A real cable.** Plug a cable in while on Wi-Fi: the map names the road ("Cable"). Several lines and a road change in the middle of a transfer are **not built**, so a transfer stays on one line.
8. **Speed on a real network.** A 1 GiB file on gigabit. The bench on loopback is about 61 MB/s on this PC; the PC's disk, not the network, is the limit.
9. **A real Mac's tags and permissions** arriving on Windows and going back (Part 1 plus: send a Mac file with a colour tag to Windows and back; the tag must still be there).
10. **Bluetooth arrange-by-distance** (Settings ▸ Super Drop ▸ Bluetooth): on this PC the Bluetooth adapter listens but did not start advertising, so only one-way hearing is expected; with two PCs or a Mac and a PC the map should put the nearer one nearer. Windows asks for Bluetooth access the first time.
11. **Share Wi-Fi** between two spare computers on different networks (never your main Wi-Fi first): the password is asked on the sharing PC, both people press, the other computer joins. Windows asks for Location the first time. Watch that **no real Wi-Fi is changed** on the PC that shares.
12. **A computer out of reach seen through another** (w_60): the drawing of "Reached through NAME" is merged. Asking through the other computer is not built.
13. **Dark mode and a high-contrast theme** on the map, the card and the settings page.
14. **Install and update** with the real installer: Super Drop works after an install, the firewall rule belongs to the installed `.exe`, and the helper starts after an update.
