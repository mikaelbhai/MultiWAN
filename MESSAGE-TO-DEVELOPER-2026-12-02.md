Hi,

Router software updates are moving to baytaar.com. Here is what I need from you.

**1. Put the router update files at this address:**

    https://baytaar.com/router/fw/

Today that address answers 404. Copy the two files from https://mikaelbhai.com/router/fw/ into it, exactly as they
are: `baytaar-fw.tar.gz` first, then `version.json`. Then check that this matches the `sha256` in `version.json`:

    curl -s https://baytaar.com/router/fw/baytaar-fw.tar.gz | sha256sum

**2. Why it matters.** The next router update (1.1.0.202612020542) makes every router check that address once an
hour. While nothing proper is there, the routers keep using mikaelbhai.com. As soon as the address has a current
version, each router switches to it for good and stops using mikaelbhai.com. An empty, broken or older copy does no
harm; the routers just stay where they are.

**3. Keep it working there.** This address is now built into the routers, so:
- Serve real files there. A redirect does not work; the router's download does not follow redirects.
- Until we retire mikaelbhai.com, publish each new update in both places, the tarball before `version.json`.
- Please also keep `baytaar.com/fw/` the same; the website's own pages read it, and it still has the Nov 20 version.
- If you later move updates to a different page or system, that is fine. Publish one update at this address first
  that points the routers at the new place. Otherwise routers stop getting updates.

**4. Also still waiting:** the website files for the site-history change (HANDOVER.md, step B2). Please deploy them
before we update the routers.

The full checklist is in HANDOVER.md in the GitHub repository, steps B, B2, C2 and D. Please tick the boxes and add a
line to the status log when done.

Thanks!
