# Davils workspace

The shape of the Davils libraries for local development with
[Kreate](https://github.com/davils-com/kreate). It declares every library and the libraries it
depends on, and nothing else: no library has to know about its siblings.

## Use

Check out this repository next to the libraries, so that `kore`, `konfetti`, … and `workspace` are
siblings, and each library on Kreate 5.7.0 or later. Then:

```bash
# A change in kore: republish kore and every library above it, in order.
./gradlew kreateLocalPublishAll --from kore

# Exactly these, nothing downstream.
./gradlew kreateLocalPublishAll --only konfetti,kollect

# What is published locally and how each library is set up.
./gradlew kreateLocalStatus
```

Every library then builds against the local `-local-SNAPSHOT` of the libraries below it instead
of their releases. `./gradlew kreateLocalClean` in a library removes what it published, and the
builds resolve releases again. CI never resolves a local build; see the
[local development safety](https://github.com/davils-com/kreate) of Kreate.

## The graph

| Library | Depends on |
|---|---|
| kore | — |
| kaml, kxml, konfetti | kore |
| kollect | konfetti |
| knot, kontinuity | kollect |
| konnect | knot, kontinuity |
| krypt | konnect |
| katalog | knot, kontinuity |
| konfig | kaml, katalog |
| kheck | konfig, krypt |
| kron | kaml, kheck |
| kontext | kaml, kheck, konnect, krypt |
| kapi | kaml, kxml, krypt |
| kostgres, kredis, kourier | kheck, krypt |
| kvant | krypt |
| kiro | knot |
| kortex | kapi, kontext, kostgres, kredis, kron, kvant, konfig, … |

The table lists the edges that decide the order; `build.gradle.kts` declares every edge of each
library's version catalog. Logging comes from `kore-kheck` in Kore, so konfetti, kollect, knot,
kontinuity and konnect do not depend on kheck. kortex and kiro are built locally only and never
take part in a release. Kreate itself stays outside the workspace: every library builds with a
released Kreate.

## Releasing several libraries

`scripts/release-train.sh` releases a set of libraries in the order of the graph: the libraries of
one level side by side, the levels one after the other.

```bash
scripts/release-train.sh --dry-run konfetti kollect knot kontinuity konnect
scripts/release-train.sh konfetti kollect knot kontinuity konnect
```

For each library it checks that `develop` is clean and signed and that `CHANGELOG.md` has an entry
for the version in `gradle.properties`. It then:

1. raises the libraries of the same train in the catalog, and writes the locks and the
   verification metadata again with local mode off, in one signed commit;
2. pushes `develop` and waits for its pipeline;
3. moves `main` to that commit and pushes the tag, then waits for the pipeline that publishes the
   release and resolves it as a consumer;
4. creates the GitHub release from the `CHANGELOG.md` entry.

It stops at the first failure and names what did not run. Run it again with the same arguments
after a fix: what is released already is skipped. A failed pipeline gets its failed jobs run once
more (`--reruns N`), because Maven Central limits requests at times.

The script signs with your key, so it runs on your machine and refuses to run in CI. kortex and
kiro never take part. A library without a change of its own is released only when one of its
dependencies changed its API (the semver check of that library says so) or a consumer needs it.

## Changing the graph

A library that gains or loses a Davils dependency changes its entry in `build.gradle.kts`. A
cycle or an edge to an undeclared library fails while the build is configured, and the check of
this repository fails with it.

## License

Apache License 2.0, see [LICENSE](LICENSE).
