# Branches, versions and release notes

## Conventions

- Branches: `feature/<name>` or `bugfixes/<name>`, PR into `main`. One issue per branch.
- **Version**: bump `ModuleVersion` in `PSComplexity.psd1` in the PR; `publish.yml`
  refuses to publish when the git tag and `ModuleVersion` disagree. Update `ReleaseNotes`
  in the same edit. `tools/Test-PSCxRelease.ps1` checks the three agree -- `ModuleVersion`, the
  CHANGELOG heading and `ReleaseNotes` -- which is CONSISTENCY, not completeness: an entry
  nobody wrote is not something it can miss.

  **`ReleaseNotes` is a list of headlines, not the entries.** The gallery prints it as plain
  text -- line breaks kept, no Markdown -- and the whole consumer block arrived there as literal
  `**` and backticks broken mid-sentence. So it holds each `### For consumers` entry's bold
  opening sentence, one line apiece, and a link to the GitHub release, whose body
  `publish.yml` takes from the same CHANGELOG section where GitHub renders it. An entry is a
  paragraph that OPENS bold; the gate refuses a block that does not, because its first entry
  would vanish from the list. `-Apply` regenerates it.
- **Unless the change ships nothing, in which case it takes neither a bump nor a CHANGELOG
  entry.** `publish.yml` stages `PSComplexity.psd1`, `PSComplexity.psm1`, `src`, `schemas`, `rules`,
  `LICENSE` and `README.md`. A branch touching only `.github/`, `tools/`, `tests/`, a config
  or this file leaves the repo at version N building a module byte-identical to the gallery's
  N, so there is nothing for a consumer to observe. The release gate refuses entries under
  `[Unreleased]` above a published `ModuleVersion` and is right to -- that is two people
  installing "N" and getting different code -- but its advice to bump applies when something
  SHIPPED changed. Otherwise drop the entry rather than claim a release, and record the
  reasoning here, beside the gate it describes. A pin bump is the usual case.

  **A change to `README.md` alone takes no bump either**, although `README.md` is staged. Nothing a
  consumer runs is different, and a version that moves for a sentence tells every consumer to
  upgrade for nothing. The packaged README catches up at the next release that ships code. This is
  decided the same way in both Fortigi modules, which gate each other; a rule one states and the
  other contradicts is the drift the parity rules exist to stop for workflows.

  **A change to comments in `src/` alone takes no bump either**, although `src/` is staged, and for
  the same reason: nothing a consumer runs is different. The packaged files catch up at the next
  release that ships code. A comment-only change has no `### For consumers` entry to write, and the
  gate would force one that says nothing.
- **ASCII only** in `src/` and `tests/` — non-ASCII without a BOM trips
  `PSUseBOMForUnicodeEncodedFile` and fails lint.
