# Self-mutation, covering suites and writing tests

**What the self-mutation 100% covers.** PSMutant mutates only lines the baseline executed, and
since its 0.6.0 a line counts as executed when the innermost command spanning it ran -- so the
continuation lines of a multi-line statement are in the set, where before they were silently left
out. A line no command spans -- a parameter declaration -- can never count as executed, so the
self config sets **`coveredLinesOnly: false`** and mutates every line. That is safe only because
coverage is gated at 100%: the lines it adds are exactly the parameter declarations, not code
nothing ran. The gate's 15 / 15 ceiling defaults USED to be among them; since #164 they are
`$script:PSCxDefaultCeiling` in `src/Config.ps1`, because 15 applies only when neither the command
line nor a config sets a ceiling and a parameter default cannot tell "not given" from "given as
15". `tests/Config.Tests.ps1` kills its mutants, and `tests/Measure.Tests.ps1` still sits a unit on
each side of each ceiling end to end. The declarations that remain are
`Position = 0 -> 1` and `0 -> (-1)` on `-Path`, **declared equivalent** in the config: `-Path` is each
command's only positional parameter, so 0, 1 and -1 bind identically. If coverage ever drops below 100%,
`coveredLinesOnly` has to come back on first, or every uncovered mutant becomes a survivor.

**The self-mutation gate runs THREE MUTANTS AT ONCE, and that is safe here for a reason worth
keeping.** `workers: 3` took 554 mutants from 289s to 142s. Every worker is a runspace in ONE
process, so they share the environment and they share `$PID` -- a test that WRITES an environment
variable, or names a temp fixture after the process id, is then a test racing itself. Nothing in
`tests/` does either: no test writes `$env:`, and every fixture already carries a GUID. Both
hazards bit PSMutant's own suite and had to be fixed there first, so this is a property to keep
rather than one to assume -- and `tests/ParallelSafety.Tests.ps1` keeps it (#188). It parses every
file in `tests/` and fails, naming file and line, on an environment write or a use of the process
id. Reads of `$env:` are fine and common; the scan tells a read from a write by the tree, not the
text. The order-independence gate does not cover this: it sees a variable a test leaks, not one
written and restored, which is still a race between workers.

`Push-Location` is fine, checked rather than assumed: a location is per-runspace, and a child
setting its own leaves both `$PWD` and `[Environment]::CurrentDirectory` alone in the parent.

**The acceptance for changing that number is TWO numbers** -- the same mutant COUNT and the same
VERDICTS as a serial run, not a score that happens to match. That is the same rule this file
already states for moving a file to a cheaper covering suite, and for the same reason: a smaller
mutant set scoring the same is precisely the failure this project exists to find in other people's
code. Measured before it was switched on: 554 both ways, identical and in order.

Three rather than `0`, which means ProcessorCount - 1. The two are the same number on the
ubuntu-latest runner a public repo gets, and `0` is worse on a developer's machine: wall clock has
an optimum and gets worse past it, because the workers share one GC heap.

**If every test fails with no error record -- even one with no assertion in it -- suspect the
installed Pester before the code.** It happened here once (PR #114) and a reinstall of that one
version fixed it. It was blamed on PSMutant at the time; Fortigi/PSMutant#156 reproduced it in a
fresh process that never loaded PSMutant, so it was a damaged install, and PSMutant's own red
baseline now says to reinstall when no failing test carried an error.

**A covering suite must be CHEAP, not only complete, and the cost is measured rather than
guessed.** Every mutant of a file re-runs that file's covering suite, so the gate costs
*mutants x suite*. `tests/Measure.Tests.ps1` takes 18 seconds because it measures real source,
and that is the right price for what it proves -- but it is the wrong price to pay 100+ times.

That is why `src/Policy.ps1` and `src/BaselineFile.ps1` exist as separate files with their own
suites rather than sitting in `Measure-PSComplexity.ps1`, and why `src/Ast.ps1` has
`tests/Ast.Tests.ps1`. Measured, not assumed: Policy's 125 mutants cost **19 minutes** against the
measuring suite and **59 seconds** against a pure one; moving the two baseline-file functions out
took another eight minutes off; and Ast's 57 mutants went from **~22s each** -- it was mapped to
*two* suites and paid for both -- to a suite that runs in 2 seconds.

**The obvious cheaper fix for Ast was tried first and is provably wrong, which is worth knowing
before anyone proposes it again.** Simply dropping the second suite gives 84% and **50** mutants
where there were 57: with fewer covered lines, `coveredLinesOnly` produces fewer candidates. A
smaller set scoring the same is precisely the failure this project exists to find in other people's
code. So the acceptance test for moving a file to a cheaper suite is **two** numbers, not one --
the same mutant COUNT and the same verdicts. A score alone cannot tell the two apart.

The eight mutants only the expensive suite had been killing were all in the naming and identity
functions, which the cheap sibling suite never exercised because it tests scores rather than names.
That is the general shape: when one suite covers something only incidentally, moving to a cheaper
one means writing the assertions that were never written. The end-to-end
proofs did not move -- `Measure.Tests.ps1` still drives all of it through `Test-PSComplexity`,
because covering a function is not covering its application and neither gate can tell the
difference. They are simply not what each mutant pays for.

Before adding a file to `mutate`, run it alone with a scratch config and look at the seconds. The
whole gate has to fit inside its CI job alongside everything else, and it reached 34 minutes once
during this work.

**Profile before choosing which half to make cheaper.** The obvious reading of an 18-second suite
is that its fixtures are expensive; measured, `tests/Measure.Tests.ps1` spends **16.7s in test
bodies against 2.3s of setup**, so sharing fixtures would have bought two seconds. The cost is 134
tests each measuring real source, which is what those tests are for. Moving mutants off the suite
is the lever; making the suite cheaper is not.

**A `_`-prefixed comment key is exempt only at the TOP level of the config.** Inside the `tests`
object it is read as a mutate path, and the run dies looking for a file named after your comment.
Found the hard way.

**The mutation config maps each source file to specific test files.** `src/Cyclomatic.ps1`
maps only to `tests/Cyclomatic.Tests.ps1`; `src/Ast.ps1` maps
only to `tests/Ast.Tests.ps1`. A test placed in the wrong file covers the code but **cannot kill its mutants**,
which has already happened once here — a ternary case landed in `Measure.Tests.ps1` and
the mutant survived a test that exercised it. Check `psmutant.self.config.json` before
choosing where a test goes.

- **A test has to live in the file the mutation config maps to.** `psmutant.self.config.json`
  maps each source file to specific test files. A test in the wrong file covers the code and
  **cannot kill its mutants** -- that has already happened here once, with a ternary case that
  landed in `Measure.Tests.ps1` and left a mutant alive. Check the mapping before choosing
  where a test goes.

- **A test that pins an ABSENCE must also pin a presence in the same call** (#29, #34). A flat
  `./src` once measured zero files, and the test pinning non-recursive scanning asserted only that
  a nested unit was missing -- so it passed over nothing and certified the bug. When a test says
  "X is excluded", it also asserts something else was included.

**An assertion about a SEPARATOR is a platform assumption.** `Should-NotBeLikeString
"*$([System.IO.Path]::DirectorySeparatorChar)*"` passed here and failed on the Linux leg, where
that character IS `/` and the correct answer is full of them. The claim it reached for -- that the
code replaces the platform separator rather than a literal backslash -- is a **no-op on Linux** and
not observable there at all, which is the same reason a hard-coded backslash once survived every
mutant while looking tested. Assert the exact string instead; it says the observable half on both
platforms and is stronger anyway.

- **The suite runs in two orders here, and both are checked.** `Invoke-Pester ./tests` discovers
  files alphabetically; the mutation baseline runs the mapped covering suites in the order
  `psmutant.self.config.json` lists them. Those orders differ, so a developer running the suite by
  hand and the gate running it never see the same sequence -- and an order-dependent suite is green
  in one and red in the other. That is not hypothetical: three CI rounds went on finding a
  variable one file cleared in an `AfterEach` and never restored.

  `tools/Test-PSCxOrderIndependence.ps1` runs the suite **reversed** and compares the environment
  before and after. The two halves fail on opposite ends of the same problem, which is why both are
  there: the reversed run catches a dependency by its **symptom** and is a probe rather than a
  proof -- one more permutation, not all of them -- while the environment comparison catches the
  **cause** and is direction-blind, firing on the file that leaks whether or not anything reads it
  yet. Only the second half would have caught that instance.

  **Two other kinds of state were tried and rejected, and the measurements are in the script.** The
  working directory cannot fire, because Pester restores it around a run -- verified with a test
  that wanders off with `Set-Location` and still leaves the location unchanged. Global variables
  fire on a *clean* suite, because Pester promotes every `-ForEach` case table to global scope, so
  keeping them would mean an allowlist that grows with the tests it is watching. A check that
  cannot fire and a check that always fires are the same defect wearing different clothes; neither
  was written and left in.

  The failure message names keys and **never values**. An environment variable holds tokens as
  often as it holds flags, and this message is printed into a build log anyone can read.
