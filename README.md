# BootyBayBroker addon

Source of the BootyBayBroker World of Warcraft addon (https://bootybaybroker.com).

Each commit is one released version, and the tag `v<version>` marks it.
`BootyBayBroker/` is the addon folder exactly as players receive it, and
`BootyBayBroker/PACKAGE-MANIFEST.sha256` lists every file's SHA-256: check it from
here with `sha256sum -c BootyBayBroker/PACKAGE-MANIFEST.sha256`.
`BootyBayBroker/Libs/` holds the embedded third-party libraries under their own
licenses.

## For addon authors

`BootyBayBroker/API.md` describes the table that other addons can ask about one item's
price and about locked bag slots, with a small file to paste. Its example code is under
the MIT No Attribution license, stated there.

The source is published so anyone can read it. `LICENSE` governs everything else.
