# Which Pester and PowerShell versions are supported, and how that is proven

*The test that compares version sentences with `pins.env` reads CLAUDE.md, not the copies below.*

**Pester version split**: the suite is written for and tested against **6.3.0**, which is what
`.github/pins.env` sets as `PESTER_VERSION` and what CI and `publish.yml` both run. It uses the
`Should-Be` assertion family, so it does not run on Pester 5 at all.

The estate pin above, and the leg range and newest leg below, are written out in prose, and
`tests/Release.Tests.ps1` holds each of those three sentences equal to what `pins.env` derives --
so this note deliberately repeats no number of its own. Reword one and that test fails, which is the intent; older
Pesters cited as measurements elsewhere in this file are history and are left alone.

That is a statement about this repo's OWN suite, not about what a consumer needs. **PSComplexity
is usable from Pester >= 5.0.0**: it is an ordinary module with two commands, and a consumer
gating on it does so from inside their own Pester run, which is not this one.
`tools/Test-PSCxPesterCompatibility.ps1` proves that separately against every version in
`PESTER_COMPAT_VERSIONS`, which is why several other Pesters are installed in CI -- it separates
"this Pester cannot run OUR suite" from "this module is broken for a Pester 5 consumer".

**The tested range is now the supported range**: one leg per minor from **5.0 to 6.3**, fourteen
in all, about four seconds each. It used to be one version, 5.7.1, and the floor the manifest
promises had never once been executed.

**One leg per MINOR, and the middle is not interpolation.** Floor-plus-latest was the first plan
and is not enough: `New-PesterConfiguration` arrived in 5.1.0, which is invisible at both ends of
the range and fatal in between. Anything landing mid-range has that shape.

**Every leg is the newest patch of its minor, the floor's included.** It used to be `5.0.0` exactly,
on the argument that the promised number should be the exercised one. A consumer does not install
5.0.0 when 5.0.4 exists, so that proved a version almost nobody runs -- and it made this the one
list needing an exemption, which anything watching these pins for staleness would have to be taught.
A rule with one exception is two rules.

**Pointed at 5.0.0, the old gate said the module was broken -- and it was the gate.** It built its
configuration with `New-PesterConfiguration`, so under 5.0.0 the command was missing, PowerShell
autoloaded a newer Pester by name, and the assemblies collided; the error named versions and never
mentioned this module. It now invokes through `Invoke-Pester -Path <file> -PassThru`, the oldest
surface Pester 5 has and identical on every version through 6.3.0 -- which is also what a consumer
writes, so the gate exercises the path it describes.

**A control that THROWS is an environment failure and must be caught as one.** The control exists
to tell "this Pester cannot run here" from "this module is broken", and the script reported that
correctly whenever the control *returned*. A throw went straight past it to the generic exit-code
check, which blames the module for any non-zero exit. Guard the call, not just its result.

Every leg is tried and every fault collected rather than stopping at the first, and an empty list
is refused: a compatibility gate over zero versions passes every time. A test asserts a leg exists
for every minor in the range, so narrowing the promise by deleting one fails the suite.

This entry read "CI pins 5.8.0, development happens on 6.1.0" -- the two the wrong way round,
and a version that is pinned nowhere. Tracked in **#10**.

- **A declared floor is exercised, or it is not a floor.** Two of them here, and they are separate
  gates on purpose: `tools/Test-PSCxPesterCompatibility.ps1` proves a consumer can gate on this
  module from inside every supported Pester, and `tools/Test-PSCxPowerShellCompatibility.ps1` proves
  the module loads and computes the same answers on every supported PowerShell.

  **Do not cross them.** The product would be 14 x 7 legs to answer two questions. Nothing in `src/`
  calls a Pester API, so one says nothing about the other. Each PowerShell leg first measures a fixture
  without Pester, so a Pester that breaks on a host is not mistaken for this module.

  **The PowerShell legs run the whole suite too** (#216), because a fixture runs only a small part of
  `src/`. Planted: `Join-Path` with a list for `-ChildPath`, which only 7.6 and later take, passes the
  fixture on 7.5 and the whole suite on 7.6, and fails the suite on 7.5. Pester 6 does not load on 7.0
  to 7.3, where it picks its .NET 8 build. The gate gives those legs a copy with Pester's Windows
  PowerShell build in that place; an older Pester has no `Should-Be`. If a later Pester drops that
  build, the gate says so. A test that cannot hold on an older host asks that host for the ability, as
  `tests/Report.Tests.ps1` does for `const` in `Test-Json`, and never compares version numbers.
  A test that passes on the runner's own PowerShell and not in a leg fails the gate, skipped or not,
  unless `$script:PSCxOlderHostGap` lists it.

  **Write `src/` for the whole range, not for the newest host** (#215). Prefer the form that means the
  same on 7.0 and on the newest PowerShell. If a newer one makes part of a line do nothing, rewrite the
  line; do not declare its mutant equivalent, because on an older host it is not. Only when no such
  form exists is a branch allowed: then in one file, `src/Compat.ps1`, on what the host can do and not
  on its version number. That file does not exist yet, because nothing needs it. Until PSMutant can run
  a mutant on more than one PowerShell (Fortigi/PSMutant#300), such a branch is not fully
  mutation-tested.

  **One leg per MINOR, and the middle is not interpolation.** `New-PesterConfiguration` arrived in
  Pester 5.1.0 -- invisible at both ends of the range and fatal in between. Every leg, the floor's
  included, is the newest patch of its minor (#120): a consumer does not install the `.0` when a
  later patch exists. A test ties the manifest's own `PowerShellVersion` to the list, so raising the
  floor without adding a leg fails the suite.

  **Compare against the current host, not against numbers written in the gate.** A leg must
  reproduce what this host measured from the same fixture. Hardcoded scores would pin the metric a
  second time -- `tests/Cognitive.Tests.ps1` already does that against the published examples -- and
  would need editing whenever the metric legitimately changes, which is exactly when a compatibility
  gate should keep working.

  **The PowerShell legs run on WINDOWS, and the floor is a Windows guarantee by decision.**
  PowerShell 7.0 and 7.1 are built on .NET Core 3.1 and .NET 5 and need libssl 1.1, which a current
  Ubuntu runner does not ship -- they die with "No usable version of libssl was found" before
  executing a line, so on Linux the gate tested 7.2 upward and reported the declared floor as a
  module failure. The Windows archives are self-contained and all of them start.

  That was left as 7.0 rather than raised to the oldest version runnable on both, and the reason is
  worth keeping so it is not re-argued: a Linux user on a current distribution will not have 7.0
  installed at all, so proving it where it can be run is the useful guarantee. If that stops being
  true -- a distribution shipping a libssl 1.1 compatibility package, or the floor moving for another
  reason -- the trade changes and the leg can move with it.

  **An unobtainable runtime is not a module failure.** Every one of these gates separates "this
  version could not be obtained or started" from "this module is wrong under it", because the whole
  family exists to stop the second accusation being made from the first's evidence.

- **A watcher that cannot see reports no faults, which looks exactly like nothing being wrong.**
  `tools/Test-PSCxPinFreshness.ps1` grew from four single pins to also cover the two per-minor
  compatibility lists, and building it turned up two ways to be silently blind. Both were caught by
  planting a stale leg and checking the watcher noticed -- never by reading the code.

  **`@(Invoke-RestMethod ...)` NESTS rather than flattens.** That cmdlet hands back a JSON array as
  a single object, so the wrap produces one element whose `.tag_name` is every tag at once, `.Count`
  is 1, a paging loop breaks after one page, and a `Where-Object` filter removes the lone nested
  entry. Assign it directly.

  **The GitHub releases API is paged**, and one page of 100 reaches back only to PowerShell 7.2.3 --
  so an unpaged request cannot see 7.0 or 7.1, and the check is blind to precisely the floor it
  exists to guard while reporting confidently on everything newer.

  **An exemption's REASON is checked too, and not by the watcher.** `PS_COMPAT_EXEMPT_MINORS`
  spares 7.6 a downloaded leg because it is the runners' own PowerShell -- true until GitHub moves
  the image, when the old minor silently loses all coverage while its exemption keeps the watcher
  quiet. `Get-GateExemptHostFault` compares each exempted minor with `$PSVersionTable` of the host
  running the suite, asserted on every CI leg and skipped off CI, so the first pull request after
  the image moves fails naming both minors and the fix.
