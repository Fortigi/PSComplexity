# The AST walk: what a unit is, what it is called, and how deep a node sits inside it.
#
# The COVERING SUITE for src/Ast.ps1, and cheap on purpose -- everything here parses a string and
# calls a function. Nothing writes a file or measures a directory.
#
# That is the whole reason it exists. Ast.ps1 was mapped to Cognitive.Tests.ps1 AND
# Measure.Tests.ps1 and paid for both on every one of its 57 mutants, at roughly 22s a mutant --
# 39% of the entire gate, for a file whose functions never touch a disk. Measured, not assumed.
#
# Dropping the second suite instead was tried first and is provably wrong: with Cognitive.Tests
# alone the score falls to 84% AND the mutant set shrinks from 57 to 50, because coveredLinesOnly
# sees fewer covered lines. A smaller set scoring the same is exactly the failure this project
# exists to find. So the eight mutants only the expensive suite killed are covered HERE instead,
# directly -- all eight are in the naming and identity functions, which Cognitive.Tests never
# exercised because it tests scores rather than names.
#
# The end-to-end proofs did not move: tests/Measure.Tests.ps1 still drives all of this through
# Measure-PSComplexity. Covering a function is not covering its application.

BeforeAll {
    $src = Join-Path (Split-Path -Parent $PSScriptRoot) 'src'
    # Every src file, discovered rather than listed. A hand-kept list here is a second copy
    # of the one in PSComplexity.psm1, and this is the copy that goes stale -- a file
    # missing from it fails with 'term not recognized' in whichever test happens to call
    # into it, which reads as a broken test rather than an unloaded file. Order does not
    # matter: every cross-file reference sits in a function body and resolves at call time.
    foreach ($f in Get-ChildItem $src -Filter *.ps1) { . $f.FullName }

    function script:Tree { param([string]$Code)
        return [System.Management.Automation.Language.Parser]::ParseInput($Code, [ref]$null, [ref]$null)
    }
    function script:Nodes { param($Ast, [string]$TypeName)
        # Collect everything, then filter. The obvious form puts $TypeName inside the FindAll
        # predicate and needs .GetNewClosure() to bind it -- which the analyzer cannot see
        # through, so it reports the parameter as unused. Filtering outside the predicate keeps
        # the reference where both PowerShell and PSScriptAnalyzer can find it.
        return @($Ast.FindAll({ param($n) $null -ne $n }, $true) |
                Where-Object { $_.GetType().Name -eq $TypeName })
    }
    function script:FirstNode { param($Ast, [string]$TypeName) return (Nodes $Ast $TypeName)[0] }
    # Unit names carry an @offset suffix, which is deliberate and unstable across fixtures.
    function script:Bare { param([string]$Name) return ($Name -replace '@\d+$', '') }
}

Describe 'Resolve-PSCxUnitBoundary' {
    It 'returns a plain function unchanged' {
        $fn = FirstNode (Tree 'function Get-Thing { 1 }') 'FunctionDefinitionAst'
        [object]::ReferenceEquals((Resolve-PSCxUnitBoundary -Boundary $fn), $fn) | Should-BeTrue
    }

    It 'resolves a method body up to the MEMBER that knows the class name' {
        # A class method's body is itself a FunctionDefinitionAst nested inside the
        # FunctionMemberAst. Both own a body, so without this the same method is discovered
        # twice, once unqualified.
        $t = Tree 'class Widget { [int] Render() { return 1 } }'
        $body = FirstNode $t 'FunctionDefinitionAst'
        (Resolve-PSCxUnitBoundary -Boundary $body).GetType().Name | Should-Be 'FunctionMemberAst'
    }
}

Describe 'Get-PSCxUnitBoundary' {
    It 'finds the nearest enclosing function' {
        $t = Tree 'function Get-Thing { if ($x) { 1 } }'
        (Get-PSCxUnitBoundary -Node (FirstNode $t 'IfStatementAst')).Name | Should-Be 'Get-Thing'
    }

    It 'returns nothing for code at file scope' {
        # Paired with the case above: top-level code has no owner, and that is what makes
        # <script-body> a unit rather than an error.
        $t = Tree 'if ($x) { 1 }'
        Get-PSCxUnitBoundary -Node (FirstNode $t 'IfStatementAst') | Should-BeNull
    }

    It 'stops at the NEAREST owner, not the outermost' {
        $t = Tree 'function Outer { function Inner { if ($x) { 1 } } }'
        (Get-PSCxUnitBoundary -Node (FirstNode $t 'IfStatementAst')).Name | Should-Be 'Inner'
    }
}

Describe 'Get-PSCxDisplayName' {
    # Where the gate's most expensive coverage gap was. Three of the eight mutants that only
    # Measure.Tests.ps1 killed live in this function, and all three are about the ORDINAL that
    # disambiguates same-named units.

    It 'leaves a unique name alone' {
        $out = Get-PSCxDisplayName -OrderedKeys @('Get-A@0', 'Get-B@10')
        $out['Get-A@0'] | Should-Be 'Get-A'
        $out['Get-B@10'] | Should-Be 'Get-B'
    }

    It 'suffixes EVERY member of a duplicate group, the first one included' {
        # Were only the second suffixed, adding an overload would silently rename the first --
        # and a baseline keyed on the name would then describe a different unit.
        $out = Get-PSCxDisplayName -OrderedKeys @('Get-A@0', 'Get-A@10')
        $out['Get-A@0'] | Should-Be 'Get-A#1'
        $out['Get-A@10'] | Should-Be 'Get-A#2'
    }

    It 'numbers a group of two, which is the boundary' {
        # The count test is -gt 1. Written -gt 2 a PAIR gets no ordinal at all and the two units
        # merge under one name; that mutant survives any fixture with three or more duplicates,
        # so the discriminating group size is exactly two.
        $out = Get-PSCxDisplayName -OrderedKeys @('Dup@0', 'Dup@5')
        @($out.Values | Sort-Object) -join ',' | Should-Be 'Dup#1,Dup#2'
    }

    It 'counts UP, so a group of three numbers 1, 2, 3' {
        # The running count is `1 + [int]$counts[...]`. Flip that + to - and the counts go
        # negative, -gt 1 is never true, and no group is ever numbered.
        $out = Get-PSCxDisplayName -OrderedKeys @('Dup@0', 'Dup@5', 'Dup@9')
        @($out.Values | Sort-Object) -join ',' | Should-Be 'Dup#1,Dup#2,Dup#3'
    }

    It 'groups on the bare name, ignoring the offset suffix' {
        # The keys differ (@0, @5) and the names do not. Strip the wrong thing and nothing is
        # ever a duplicate.
        (Get-PSCxDisplayName -OrderedKeys @('Same@0', 'Same@5')).Values |
            Should-NotContainCollection 'Same'
    }

    It 'keeps distinct names distinct even when one group repeats' {
        $out = Get-PSCxDisplayName -OrderedKeys @('Dup@0', 'Dup@5', 'Solo@9')
        $out['Solo@9'] | Should-Be 'Solo'
    }

    It 'returns an empty map for no keys' {
        (Get-PSCxDisplayName -OrderedKeys @()).Count | Should-Be 0
    }
}

Describe 'Get-PSCxUnitOwnName' {
    It 'names a function by its own name' {
        $fn = FirstNode (Tree 'function Get-Thing { 1 }') 'FunctionDefinitionAst'
        Get-PSCxUnitOwnName -Boundary $fn | Should-Be 'Get-Thing'
    }

    # Adding `global:` must not rename the unit: the name is its baseline and acceptance key.
    It 'drops the <Prefix> scope modifier from a function name (#158)' -ForEach @(
        @{ Prefix = 'global:' }, @{ Prefix = 'script:' }, @{ Prefix = 'local:' }, @{ Prefix = 'private:' }, @{ Prefix = 'GLOBAL:' }
    ) {
        $fn = FirstNode (Tree "function $($Prefix)Get-Thing { 1 }") 'FunctionDefinitionAst'
        Get-PSCxUnitOwnName -Boundary $fn | Should-Be 'Get-Thing'
    }

    It 'leaves a name merely starting like a scope modifier as written' {
        # Anchored on the whole word and its colon: 'globalish:' is not a scope.
        $fn = FirstNode (Tree 'function globalish:Get-Thing { 1 }') 'FunctionDefinitionAst'
        Get-PSCxUnitOwnName -Boundary $fn | Should-Be 'globalish:Get-Thing'
    }

    It 'qualifies a class member with its class' {
        $m = FirstNode (Tree 'class Widget { [int] Render() { return 1 } }') 'FunctionMemberAst'
        Get-PSCxUnitOwnName -Boundary $m | Should-Be 'Widget.Render'
    }

    It 'names a constructor after its class, twice' {
        $m = FirstNode (Tree 'class Order { Order() { $this.X = 1 } }') 'FunctionMemberAst'
        Get-PSCxUnitOwnName -Boundary $m | Should-Be 'Order.Order'
    }
}

Describe 'Get-PSCxUnitName' {
    It 'qualifies a nested function with the one enclosing it' {
        # A bare name is not unique: Get-Inner defined inside two different outer functions
        # produced two rows reading the same, so anything keyed on the name merged them.
        $t = Tree 'function Outer { function Inner { 1 } }'
        $inner = @(Nodes $t 'FunctionDefinitionAst' | Where-Object Name -eq 'Inner')[0]
        Bare (Get-PSCxUnitName -Boundary $inner) | Should-Be 'Outer/Inner'
    }

    It 'does not qualify a top-level function with anything' {
        $fn = FirstNode (Tree 'function Solo { 1 }') 'FunctionDefinitionAst'
        Bare (Get-PSCxUnitName -Boundary $fn) | Should-Be 'Solo'
    }

    It 'never names a class method twice, although its body is a unit owner too' {
        # The walk resolves each enclosing owner before comparing, so the member and its own
        # body do not both contribute. Unresolved, this reads 'Widget.Render/Widget.Render'.
        $m = FirstNode (Tree 'class Widget { [int] Render() { return 1 } }') 'FunctionMemberAst'
        Bare (Get-PSCxUnitName -Boundary $m) | Should-Be 'Widget.Render'
    }

    It 'qualifies a function nested inside a class method' {
        $t = Tree 'class Widget { [int] Render() { function Helper { 1 } ; return 1 } }'
        $h = @(Nodes $t 'FunctionDefinitionAst' | Where-Object Name -eq 'Helper')[0]
        Bare (Get-PSCxUnitName -Boundary $h) | Should-Be 'Widget.Render/Helper'
    }

    It 'suffixes the START OFFSET, so two units on ONE line stay distinct' {
        # A line is not unique. Two functions written on one physical line shared a key and had
        # their scores ADDED, so the file reported a unit that exists nowhere in the source.
        $t = Tree 'function A { 1 } ; function B { 2 }'
        $names = @(Nodes $t 'FunctionDefinitionAst' | ForEach-Object { Get-PSCxUnitName -Boundary $_ })
        @($names | Sort-Object -Unique).Count | Should-Be 2
        $names[0] | Should-MatchString '@\d+$'
    }
}

Describe 'Get-PSCxUnitKey' {
    It 'is the unit name inside a function' {
        $t = Tree 'function Get-Thing { if ($x) { 1 } }'
        Bare (Get-PSCxUnitKey -Node (FirstNode $t 'IfStatementAst')) | Should-Be 'Get-Thing'
    }

    It 'is the script-body key for code outside any unit' {
        # The name avoids angle brackets on purpose: Pester 6 reads <...> in a test name as a
        # -ForEach placeholder and fails to build the block.
        # The paired half, and the one that matters: forcing the boundary test true means no
        # node is ever attributed to the script body, so top-level decisions land on whichever
        # unit happens to be nearby.
        $t = Tree 'if ($x) { 1 }'
        Get-PSCxUnitKey -Node (FirstNode $t 'IfStatementAst') | Should-Be '<script-body>'
    }
}

Describe 'Get-PSCxNesting' {
    It 'is zero for a decision directly inside a unit' {
        $t = Tree 'function F { if ($x) { 1 } }'
        Get-PSCxNesting -Node (FirstNode $t 'IfStatementAst') | Should-Be 0
    }

    It 'counts each nesting-raising ancestor' {
        $t = Tree 'function F { if ($a) { if ($b) { if ($c) { 1 } } } }'
        $inner = @(Nodes $t 'IfStatementAst')[-1]
        Get-PSCxNesting -Node $inner | Should-Be 2
    }

    It 'stops at the unit boundary rather than counting through it' {
        # A function declared inside three ifs starts its own count at zero. Walking past the
        # boundary would charge a nested helper for the nesting of the code around it.
        $t = Tree 'if ($a) { if ($b) { function F { if ($c) { 1 } } } }'
        $inner = @(Nodes $t 'IfStatementAst')[-1]
        Get-PSCxNesting -Node $inner | Should-Be 0
    }
}

Describe 'Get-PSCxUnitSpan (#166)' {
    It 'gives each unit the offsets of its own text, and leaves the script body out' {
        $code = "function F { 1 }`nclass C {`n    [int] `$P = 1`n    [int] M() { return 1 }`n}"
        $spans = Get-PSCxUnitSpan -Ast (Tree $code)
        (@($spans.Keys | ForEach-Object { Bare $_ } | Sort-Object) -join ',') | Should-Be 'C.M,C.P,F'
        $f = $spans[@($spans.Keys | Where-Object { (Bare $_) -eq 'F' })[0]]
        "$($f.Start)/$($f.End)/$($f.StartLine)/$($f.EndLine)" | Should-Be '0/16/1/1'
    }

    It 'gives the line each unit ends on (#168)' {
        $spans = Get-PSCxUnitSpan -Ast (Tree "`nfunction F {`n  1`n}`n")
        $spans[@($spans.Keys)[0]].EndLine | Should-Be 4
    }

    It 'gives a method the extent of the MEMBER, not of its body' {
        # The member starts at its return type; the FunctionDefinitionAst inside starts later.
        $code = "class C {`n    [int] M() { return 1 }`n}"
        $spans = Get-PSCxUnitSpan -Ast (Tree $code)
        $m = $spans[@($spans.Keys)[0]]
        $code.Substring($m.Start, $m.End - $m.Start) | Should-Be '[int] M() { return 1 }'
    }

    It 'agrees with the unit table about which units exist and where they start' {
        $code = "function A { 1 }`nfunction B { function C { 2 } }`nenum E { Red = 1 }`nclass K { [int] `$X }"
        $t = Tree $code
        $spans = Get-PSCxUnitSpan -Ast $t
        $table = Get-PSCxUnitTable -Ast $t
        (@($table.Keys | Where-Object { $_ -ne '<script-body>' } | Sort-Object) -join ',') | Should-Be (@($spans.Keys | Sort-Object) -join ',')
        foreach ($k in $spans.Keys) { $table[$k] | Should-Be $spans[$k].StartLine }
    }
}

Describe 'Get-PSCxUnitTable' {
    It 'always contains the script body, at line 1' {
        # The line is a literal 1. A decision-free file must still report a unit, and it must
        # report it at the top of the file rather than wherever the first node happens to sit.
        $t = Get-PSCxUnitTable -Ast (Tree '$x = 1')
        $t['<script-body>'] | Should-Be 1
    }

    It 'lists every function with its start line' {
        $code = "function A { 1 }`nfunction B { 2 }"
        $t = Get-PSCxUnitTable -Ast (Tree $code)
        $lines = @($t.GetEnumerator() | Where-Object { (Bare $_.Key) -eq 'B' } | ForEach-Object Value)
        $lines[0] | Should-Be 2
    }

    It 'lists a class method once, qualified' {
        $t = Get-PSCxUnitTable -Ast (Tree 'class Widget { [int] Render() { return 1 } }')
        @($t.Keys | ForEach-Object { Bare $_ } | Where-Object { $_ -eq 'Widget.Render' }).Count |
            Should-Be 1
    }

    It 'counts an INITIALISED property as a unit' {
        # There is code in an initialiser, so there is something to measure.
        $t = Get-PSCxUnitTable -Ast (Tree 'class Widget { [int] $Size = 3 }')
        @($t.Keys | ForEach-Object { Bare $_ }) | Should-ContainCollection 'Widget.Size'
    }

    It 'does NOT count an uninitialised property' {
        $t = Get-PSCxUnitTable -Ast (Tree 'class Widget { [int] $Size }')
        @($t.Keys | ForEach-Object { Bare $_ }) | Should-NotContainCollection 'Widget.Size'
    }

    It 'does NOT count an enum member, however it is written' {
        # An enum member is a PropertyMemberAst too, and an initialised one would otherwise
        # become a unit while a bare one would not -- making an enum's complexity depend on
        # whether anyone numbered its members. A label is not code.
        #
        # BOTH members, because the guard is `(-not $isEnumMember) -and [bool]$x.InitialValue`:
        # flip that -and to -or and the numbered member comes back as a unit while the bare one
        # still does not, so a fixture with only one of the two cannot tell them apart.
        $t = Get-PSCxUnitTable -Ast (Tree 'enum Colour { Red = 1 ; Green }')
        $names = @($t.Keys | ForEach-Object { Bare $_ })
        $names | Should-NotContainCollection 'Colour.Red'
        $names | Should-NotContainCollection 'Colour.Green'
        # And the paired half: an ordinary class property with the same shape IS a unit, so
        # this is not passing because nothing is ever counted.
        $c = Get-PSCxUnitTable -Ast (Tree 'class Palette { [int] $Red = 1 }')
        @($c.Keys | ForEach-Object { Bare $_ }) | Should-ContainCollection 'Palette.Red'
    }

    It 'keeps two same-named units apart by offset' {
        $t = Get-PSCxUnitTable -Ast (Tree 'function Dup { 1 } ; function Dup { 2 }')
        @($t.Keys | Where-Object { (Bare $_) -eq 'Dup' }).Count | Should-Be 2
    }
}

Describe 'Test-PSCxSelfCall' {
    It 'is true for a call to the enclosing function' {
        Test-PSCxSelfCall -Node (FirstNode (Tree 'function Get-Thing { Get-Thing }') 'CommandAst') | Should-BeTrue
    }

    It 'is false for a call to another command' {
        Test-PSCxSelfCall -Node (FirstNode (Tree 'function Get-Thing { Get-Other }') 'CommandAst') | Should-BeFalse
    }

    # The function each side NAMES, not the text (#158).
    It 'is true for <Name>' -ForEach @(
        @{ Name = 'a module-qualified call'; Code = 'function Get-Thing { MyMod\Get-Thing }' }
        @{ Name = 'a module whose name has dots'; Code = 'function Get-Thing { My.Module\Get-Thing }' }
        @{ Name = 'a call with a scope modifier'; Code = 'function Get-Thing { script:Get-Thing }' }
        @{ Name = 'a bare call inside a function defined with one'; Code = 'function global:Get-Thing { Get-Thing }' }
        @{ Name = 'a qualified, scoped call inside a scoped function'; Code = 'function private:Get-Thing { MyMod\local:Get-Thing }' }
    ) {
        Test-PSCxSelfCall -Node (FirstNode (Tree $Code) 'CommandAst') | Should-BeTrue
    }

    # A PATH runs a script, not this function, however its leaf reads.
    It 'is false for <Name>' -ForEach @(
        @{ Name = 'a relative script path'; Code = 'function Get-Thing { .\Get-Thing }' }
        @{ Name = 'a rooted script path'; Code = 'function Get-Thing { C:\Get-Thing }' }
        @{ Name = 'a path of two segments'; Code = 'function Get-Thing { a\b\Get-Thing }' }
        @{ Name = 'a home-relative path'; Code = 'function Get-Thing { ~\Get-Thing }' }
        @{ Name = 'a forward-slash path'; Code = 'function Get-Thing { a/Get-Thing }' }
    ) {
        Test-PSCxSelfCall -Node (FirstNode (Tree $Code) 'CommandAst') | Should-BeFalse
    }

    It 'is false inside a class method, so recursion is not attributed to an outer function' {
        # A bare command inside a method is a command lookup, never a call to the method.
        $t = Tree 'function Outer { class W { [int] M() { Outer ; return 1 } } }'
        Test-PSCxSelfCall -Node (FirstNode $t 'CommandAst') | Should-BeFalse
    }

    It 'is false inside a class method for a bare command spelling the method''s own name' {
        # The case the class-member guard exists for: compared by name, `M` inside `M()` would
        # read as recursion. A method recurses through `$this`, which a different collector counts.
        Test-PSCxSelfCall -Node (FirstNode (Tree 'class W { [int] M() { M ; return 1 } }') 'CommandAst') | Should-BeFalse
    }

    It 'is false at file scope, even for a command with no readable name' {
        # Neither side has a name there: `& $cmd` names nothing and file scope is no function, and
        # two absent names must not read as the same name.
        Test-PSCxSelfCall -Node (FirstNode (Tree 'Get-Thing') 'CommandAst') | Should-BeFalse
        Test-PSCxSelfCall -Node (FirstNode (Tree '& $cmd') 'CommandAst') | Should-BeFalse
    }

    It 'is false for a command with no readable name inside a function' {
        Test-PSCxSelfCall -Node (FirstNode (Tree 'function Get-Thing { & $cmd }') 'CommandAst') | Should-BeFalse
    }

    # A command with no name can still run the function it sits in (#182).
    It 'is true for <Name>' -ForEach @(
        @{ Name = 'its body through the function drive'; Code = 'function Get-Thing { & ${function:Get-Thing} }' }
        @{ Name = 'the function drive, with an argument after it'; Code = 'function Get-Thing { & ${function:Get-Thing} 1 }' }
        @{ Name = 'the function drive, dot-sourced'; Code = 'function Get-Thing { . ${function:Get-Thing} }' }
        @{ Name = 'the function drive, from a function defined with a scope modifier'; Code = 'function global:Get-Thing { & ${function:Get-Thing} }' }
        @{ Name = 'an unhyphenated name, which needs no braces'; Code = 'function fib { & $function:fib }' }
        @{ Name = 'the running command'; Code = 'function Get-Thing { & $MyInvocation.MyCommand }' }
        @{ Name = 'the running command by name'; Code = 'function Get-Thing { & $MyInvocation.MyCommand.Name }' }
        @{ Name = 'the running command, inside a block-less construct'; Code = 'function Get-Thing { if ($x) { & $MyInvocation.MyCommand } }' }
    ) {
        Test-PSCxSelfCall -Node (FirstNode (Tree $Code) 'CommandAst') | Should-BeTrue
    }

    It 'is false for <Name>' -ForEach @(
        # `$function:Get-Thing` is `$function:Get` then the text `-Thing`: it runs nothing.
        @{ Name = 'an unbraced hyphenated name, which is not this function'; Code = 'function Get-Thing { & $function:Get-Thing }' }
        @{ Name = 'another function on the function drive'; Code = 'function Get-Thing { & ${function:Get-Other} }' }
        @{ Name = 'a variable that only ends in the name'; Code = 'function Get-Thing { & ${env:Get-Thing} }' }
        @{ Name = 'an ordinary variable'; Code = 'function Get-Thing { & $Get }' }
        @{ Name = 'a script path, inside a function'; Code = 'function Get-Thing { & $PSCommandPath }' }
        @{ Name = 'the running script path, inside a function'; Code = 'function Get-Thing { & $MyInvocation.MyCommand.Path }' }
        @{ Name = 'a longer member chain'; Code = 'function Get-Thing { & $MyInvocation.MyCommand.Name.Trim }' }
        @{ Name = 'the running command inside a script block'; Code = 'function Get-Thing { & { & $MyInvocation.MyCommand } }' }
    ) {
        $t = Tree $Code
        # The LAST command: in the script-block case the outer `& { }` is a command too.
        Test-PSCxSelfCall -Node (Nodes $t 'CommandAst')[-1] | Should-BeFalse
    }
}

Describe 'Test-PSCxScriptSelfCall' {
    # The <script-body> unit's recursion (#182). Parsed WITH a file name, as Parser::ParseFile does,
    # because the third form compares against it.
    BeforeAll {
        function script:ScriptCall { param([string]$Code, [string]$File = '/repo/scripts/Get-Self.ps1')
            $t = [System.Management.Automation.Language.Parser]::ParseInput($Code, $File, [ref]$null, [ref]$null)
            return Test-PSCxSelfCall -Node (Nodes $t 'CommandAst')[-1]
        }
    }

    It 'is true for <Name>' -ForEach @(
        @{ Name = 'the script path'; Code = '& $PSCommandPath 1' }
        @{ Name = 'the script path, dot-sourced'; Code = '. $PSCommandPath' }
        @{ Name = 'the script path, quoted'; Code = '& "$PSCommandPath" 1' }
        @{ Name = 'the running script'; Code = '& $MyInvocation.MyCommand 1' }
        @{ Name = 'the running script by path'; Code = '& $MyInvocation.MyCommand.Path 1' }
        @{ Name = 'its own name, relative'; Code = '.\Get-Self.ps1 1' }
        @{ Name = 'its own name, relative, forward slash'; Code = './Get-Self.ps1 1' }
        @{ Name = 'its own name, single-quoted'; Code = "& '.\Get-Self.ps1' 1" }
        @{ Name = 'its own name beside the script'; Code = '& "$PSScriptRoot\Get-Self.ps1" 1' }
        @{ Name = 'its own name beside the script, unquoted, forward slash'; Code = '& $PSScriptRoot/Get-Self.ps1 1' }
        @{ Name = 'the script path inside a script block'; Code = '& { & $PSCommandPath }' }
    ) {
        ScriptCall $Code | Should-BeTrue
    }

    It 'is false for <Name>' -ForEach @(
        @{ Name = 'an ordinary command'; Code = 'Get-Item x' }
        @{ Name = 'a variable'; Code = '& $cmd' }
        @{ Name = 'another script beside it'; Code = '.\Get-Other.ps1' }
        @{ Name = 'its name bare, which is a PATH lookup'; Code = 'Get-Self.ps1' }
        @{ Name = 'its name in another folder'; Code = '.\lib\Get-Self.ps1' }
        @{ Name = 'its name as a suffix of another'; Code = '.\Not-Get-Self.ps1' }
        @{ Name = 'its name with something after it'; Code = '.\Get-Self.ps1.bak' }
        @{ Name = 'a regex metacharacter where the dot is'; Code = '.\Get-SelfXps1' }
        @{ Name = 'the running script by name, which is a PATH lookup'; Code = '& $MyInvocation.MyCommand.Name' }
        @{ Name = 'the running script inside a script block'; Code = '& { & $MyInvocation.MyCommand }' }
        @{ Name = 'a path variable that only starts the same'; Code = '& $PSCommandPathX' }
        @{ Name = 'another root variable'; Code = '& "$HOME\Get-Self.ps1"' }
    ) {
        ScriptCall $Code | Should-BeFalse
    }

    It 'is false for <Name> when the tree records no file' -ForEach @(
        # A tree parsed from text has no file name, so there is nothing for a path to be -- and an
        # empty name must not turn the pattern into "the folder itself".
        @{ Name = 'its own name'; Code = '.\Get-Self.ps1 1' }
        @{ Name = 'the folder beside it'; Code = '& "$PSScriptRoot/"' }
    ) {
        Test-PSCxSelfCall -Node (FirstNode (Tree $Code) 'CommandAst') | Should-BeFalse
    }

    It 'is false for the script path inside a function -- that is the function''s unit, and runs the script' {
        ScriptCall 'function Get-Thing { & $PSCommandPath }' | Should-BeFalse
    }

    It 'counts the running command in a function nested inside a script block' {
        # The walk stops at the unit's own definition: a block OUTSIDE the function is not
        # between the command and the function's body.
        $t = Tree '& { function Get-Thing { & $MyInvocation.MyCommand } }'
        Test-PSCxSelfCall -Node (Nodes $t 'CommandAst')[-1] | Should-BeTrue
    }
}

Describe 'Get-PSCxEnclosingMethod' {
    It 'returns the member for a node inside a class method' {
        $t = Tree 'class W { [int] M() { if ($x) { return 1 } return 0 } }'
        (Get-PSCxEnclosingMethod -Node (FirstNode $t 'IfStatementAst')).Name | Should-Be 'M'
    }

    It 'is null inside an ordinary function' {
        $t = Tree 'function F { if ($x) { 1 } }'
        Get-PSCxEnclosingMethod -Node (FirstNode $t 'IfStatementAst') | Should-BeNull
    }
}

Describe 'Test-PSCxFlowCommand' {
    It 'is true for a control-flow cmdlet' {
        Test-PSCxFlowCommand -Node (FirstNode (Tree 'Where-Object { $_ }') 'CommandAst') |
            Should-BeTrue
    }

    It 'is true for the alias spelling too' {
        # Matched on the name as WRITTEN: % and ForEach-Object are one command at run time and
        # different text to a static walk.
        Test-PSCxFlowCommand -Node (FirstNode (Tree '1..3 | % { $_ }') 'CommandAst') |
            Should-BeTrue
    }

    It 'is false for an ordinary command' {
        Test-PSCxFlowCommand -Node (FirstNode (Tree 'Get-Item x') 'CommandAst') | Should-BeFalse
    }

    It 'is false for a node that is not a command at all' {
        Test-PSCxFlowCommand -Node (FirstNode (Tree 'if ($x) { 1 }') 'IfStatementAst') |
            Should-BeFalse
    }

    It 'is false for a command invoked through a variable, which has no name' {
        # `& $cmd` has no command name. There is deliberately no null guard for it -- -contains
        # already answers false -- and a guard would be unreachable by any observation.
        Test-PSCxFlowCommand -Node (FirstNode (Tree '& $cmd 1') 'CommandAst') | Should-BeFalse
    }

    It 'is true for the .Where() and .ForEach() methods, in any case (#159)' {
        Test-PSCxFlowCommand -Node (FirstNode (Tree '$x.Where({ $_ })') 'InvokeMemberExpressionAst') |
            Should-BeTrue
        Test-PSCxFlowCommand -Node (FirstNode (Tree '$x.foreach({ $_ })') 'InvokeMemberExpressionAst') |
            Should-BeTrue
    }

    It 'is false for an ordinary method' {
        # Paired with the case above: an answer of true for every member call would pass it.
        Test-PSCxFlowCommand -Node (FirstNode (Tree '$x.Add(1)') 'InvokeMemberExpressionAst') |
            Should-BeFalse
    }

    It 'is false for a STATIC method of the same name' {
        # The intrinsics are instance methods. The name matches here and only the static test
        # refuses it, which is what pins the -and between the two.
        Test-PSCxFlowCommand -Node (FirstNode (Tree '[Thing]::Where({ $_ })') 'InvokeMemberExpressionAst') |
            Should-BeFalse
    }

    It 'is false for a method whose name is computed, which has no name to read' {
        Test-PSCxFlowCommand -Node (FirstNode (Tree '$x.$m({ $_ })') 'InvokeMemberExpressionAst') |
            Should-BeFalse
    }
}

Describe 'the AST index' {
    # Get-PSCxUnitBoundary and Get-PSCxNesting used to walk up from every node they were asked
    # about, and twelve call sites ask once per matched node -- quadratic where node count and
    # depth grow together. One pre-order pass now computes both for every node, because each is
    # defined against the node's PARENT.

    It 'indexes a class constructor, whose synthesised base() call FindAll never returns (#154)' {
        # The one parent the walk does not visit before its children: PowerShell gives every
        # constructor an implicit base() call, and FindAll yields that call's arguments without
        # the call. Reading the parent's type from what the walk recorded found nothing there,
        # and indexing by that nothing threw -- on the first class with a constructor.
        $t = Tree 'class C { C() { if ($a) { 1 } } }'
        Initialize-PSCxAstIndex -Root $t
        $orphans = @($t.FindAll({ param($x) $x.Parent -is [System.Management.Automation.Language.BaseCtorInvokeMemberExpressionAst] }, $true))
        $orphans.Count | Should-BeGreaterThan 0
        # They belong to the constructor, and so does its real body.
        (@($orphans | ForEach-Object { Bare (Get-PSCxUnitKey -Node $_) } | Sort-Object -Unique) -join '|') | Should-Be 'C.C'
        Get-PSCxUnitKey -Node @(Nodes $t 'IfStatementAst')[0] | Should-BeLikeString 'C.C@*'
        Get-PSCxNesting -Node @(Nodes $t 'ConstantExpressionAst')[0] | Should-Be 1
    }

    It 'gives code in a base() call to its constructor, at the depth it has there: <Name> (#241)' -ForEach @(
        @{ Name = 'one if'; Unit = 'B.B'; Depth = 0
            Code = 'class B : A { B($x) : base($(if ($x) { 1 })) { } }' }
        @{ Name = 'an if inside an if'; Unit = 'B.B'; Depth = 1
            Code = 'class B : A { B($x) : base($(if ($a) { if ($x) { 1 } })) { } }' }
        @{ Name = 'an if inside a script block'; Unit = 'B.B'; Depth = 1
            Code = 'class B : A { B($x) : base({ if ($x) { 1 } }) { } }' }
        @{ Name = 'over several lines, in the second argument'; Unit = 'B.B'; Depth = 0
            Code = 'class B : A {', '  B($x) : base(', '    1,', '    $(if ($x) { 1 })', '  ) { }', '}' -join "`n" }
        @{ Name = 'a class defined inside a function and an if'; Unit = 'F/B.B'; Depth = 0
            Code = 'function F { if ($a) { class B : A { B($x) : base($(if ($x) { 1 })) { } } } }' }
        @{ Name = 'a function defined in the argument'; Unit = 'B.B/G'; Depth = 0
            Code = 'class B : A { B($x) : base($(if ($a) { function G { if ($x) { 1 } } })) { } }' }
    ) {
        $inner = @(Nodes (Tree $Code) 'IfStatementAst')[-1]
        Bare (Get-PSCxUnitKey -Node $inner) | Should-Be $Unit
        Get-PSCxNesting -Node $inner | Should-Be $Depth
    }

    It 'leaves code beside the class in the script body' {
        # Paired with the cases above: an index that gave every orphan-like node to the last
        # constructor would pass them.
        $t = Tree 'class B : A { B($x) : base($(if ($x) { 1 })) { } }; if ($y) { 2 }'
        Get-PSCxUnitKey -Node @(Nodes $t 'IfStatementAst')[-1] | Should-Be '<script-body>'
    }

    It 'finds the root from a node buried deep in the tree' {
        $t = Tree 'function F { if ($a) { if ($b) { if ($c) { 1 } } } }'
        $inner = @(Nodes $t 'IfStatementAst')[-1]
        [object]::ReferenceEquals((Get-PSCxAstRoot -Node $inner), $t) | Should-BeTrue
    }

    It 'returns the root itself when given the root' {
        $t = Tree '$x = 1'
        [object]::ReferenceEquals((Get-PSCxAstRoot -Node $t), $t) | Should-BeTrue
    }

    It 'gives the same answers after the tables are cleared' {
        # Clearing is about memory, not correctness: the index rebuilds on the next miss, and the
        # answer must not depend on whether it happened to be warm.
        $t = Tree 'function F { if ($a) { if ($b) { 1 } } }'
        $inner = @(Nodes $t 'IfStatementAst')[-1]
        $warm = Get-PSCxNesting -Node $inner
        Clear-PSCxAstCache
        Get-PSCxNesting -Node $inner | Should-Be $warm
        $warm | Should-Be 1
    }

    It 'keeps two structurally identical trees apart' {
        # The tables are keyed by node REFERENCE. Value equality would conflate two nodes with the
        # same content, and these two trees are character-for-character identical -- so an index
        # built for one would silently answer for the other.
        $code = 'function F { if ($a) { if ($b) { 1 } } }'
        $t1 = Tree $code
        $t2 = Tree $code
        $n1 = @(Nodes $t1 'IfStatementAst')[-1]
        $n2 = @(Nodes $t2 'IfStatementAst')[-1]
        Get-PSCxNesting -Node $n1 | Should-Be 1
        # Answered from t2's own index, built on its own miss.
        Get-PSCxNesting -Node $n2 | Should-Be 1
        [object]::ReferenceEquals((Get-PSCxUnitBoundary -Node $n1), (Get-PSCxUnitBoundary -Node $n2)) |
            Should-BeFalse
    }

    It 'answers for a node beside the first one asked about' {
        # One query records the node asked about and its ancestors, and nothing else. A node
        # beside them is worked out when it is asked about, from the ancestors the two share.
        $t = Tree 'function Outer { if ($a) { 1 } } function Other { if ($b) { if ($c) { 2 } } }'
        Clear-PSCxAstCache
        $first = @(Nodes $t 'IfStatementAst')[0]
        Get-PSCxNesting -Node $first | Should-Be 0
        $deepest = @(Nodes $t 'IfStatementAst')[-1]
        Get-PSCxNesting -Node $deepest | Should-Be 1
        (Get-PSCxUnitBoundary -Node $deepest).Name | Should-Be 'Other'
    }

    It 'restarts the nesting count at every unit boundary' {
        # A function declared three ifs deep starts its own count at zero. Carrying the enclosing
        # nesting across the boundary would charge a nested helper for the code around it.
        $t = Tree 'if ($a) { if ($b) { function F { if ($c) { 1 } } } }'
        $inner = @(Nodes $t 'IfStatementAst')[-1]
        Get-PSCxNesting -Node $inner | Should-Be 0
    }

    It 'counts only ancestors that RAISE nesting' {
        # A unit's own body owner does not, and neither does an ordinary statement -- otherwise
        # every increment is inflated by the structure that merely contains it.
        $t = Tree 'function F { if ($a) { 1 } }'
        Get-PSCxNesting -Node (FirstNode $t 'IfStatementAst') | Should-Be 0
    }
}

Describe 'Initialize-PSCxNodePlace' {
    BeforeAll {
        # Ifs nested 60 deep in a function: the depth of each is its position.
        $script:deepCode = 'function F { ' + ('if ($a) { ' * 60) + '1' + (' }' * 60) + ' }'
    }

    It 'gives every node of a deep chain its own depth, asked <Order>' -ForEach @(
        @{ Order = 'deepest first' }, @{ Order = 'outermost first' }, @{ Order = 'from the middle' }
    ) {
        # Depths worked out on the way UP are right for the node asked about and one too high for
        # each node passed. The total over a deep chain shows that; one node in a small fixture
        # does not.
        $ifs = @(Nodes (Tree $script:deepCode) 'IfStatementAst')
        $ask = switch ($Order) {
            'deepest first' { 59..0 }
            'outermost first' { 0..59 }
            'from the middle' { @(30) + 0..59 }
        }
        foreach ($i in $ask) { Get-PSCxNesting -Node $ifs[$i] | Should-Be $i }
        (@($ifs | ForEach-Object { Get-PSCxNesting -Node $_ }) | Measure-Object -Sum).Sum | Should-Be 1770
    }

    It 'records every ancestor of the node, and nothing beside them' {
        $t = Tree 'function F { if ($a) { if ($b) { 1 } } }; if ($c) { 2 }'
        $ifs = @(Nodes $t 'IfStatementAst')
        Clear-PSCxAstCache
        Get-PSCxNesting -Node $ifs[1] | Should-Be 1
        $script:PSCxNestingCache[$ifs[0]] | Should-Be 0
        $script:PSCxBoundaryCache[$ifs[0]].Name | Should-Be 'F'
        $script:PSCxNestingCache[$t] | Should-Be 0
        $script:PSCxNestingCache.ContainsKey($ifs[2]) | Should-BeFalse
    }

    It 'starts from the nearest ancestor already known instead of from the root' {
        # Going to the root for every node is quadratic on a deep file and gives the same answers,
        # so only planted ones show it: these are inherited, not worked out again.
        $ifs = @(Nodes (Tree $script:deepCode) 'IfStatementAst')
        Get-PSCxNesting -Node $ifs[10] | Should-Be 10
        $script:PSCxNestingCache[$ifs[10]] = 500
        $script:PSCxBoundaryCache[$ifs[10]] = 'planted'
        Get-PSCxNesting -Node $ifs[12] | Should-Be 502
        Get-PSCxUnitBoundary -Node $ifs[12] | Should-Be 'planted'
    }

    It 'is not asked again for a node already known' {
        # Asking it anyway changes no answer, only the time: this read happens once per scoring row.
        $n = FirstNode (Tree 'function F { if ($a) { 1 } }') 'IfStatementAst'
        Get-PSCxNesting -Node $n | Should-Be 0
        Mock Initialize-PSCxNodePlace { }
        Get-PSCxNesting -Node $n | Should-Be 0
        (Get-PSCxUnitBoundary -Node $n).Name | Should-Be 'F'
        Should-NotInvoke Initialize-PSCxNodePlace
    }
}

Describe 'the AST index, where it can be got wrong invisibly' {
    It 'gives a TOP-LEVEL node a nesting of zero' {
        # The root is seeded at zero and every top-level node inherits from it, so seeding it at
        # one shifts every script-body increment up by one. A fixture whose decisions all sit
        # INSIDE a function cannot see that: their chain stops at the function boundary, where the
        # count restarts. This one has no function at all.
        $t = Tree 'if ($x) { 1 }'
        Get-PSCxNesting -Node (FirstNode $t 'IfStatementAst') | Should-Be 0
    }

    It 'gives the root itself a nesting of zero' {
        $t = Tree '$x = 1'
        Get-PSCxNesting -Node $t | Should-Be 0
    }

    It 'READS the boundary index rather than recomputing it' {
        # The cache hit is invisible in the output: rebuilding the index on every query returns
        # exactly the same answers, just slower -- so nothing but this distinguishes a working
        # memo from one that never hits, and the whole point of the change is that it hits.
        #
        # Poisoning the entry is what makes it observable. A read returns the planted value; a
        # rebuild returns the true one.
        $t = Tree 'function F { if ($a) { 1 } }'
        $n = FirstNode $t 'IfStatementAst'
        Get-PSCxUnitBoundary -Node $n | Out-Null
        $script:PSCxBoundaryCache[$n] = 'planted'
        Get-PSCxUnitBoundary -Node $n | Should-Be 'planted'
        Clear-PSCxAstCache
        (Get-PSCxUnitBoundary -Node $n).Name | Should-Be 'F'
    }

    It 'READS a boundary cached as $null too, rather than taking it for a miss (#155)' {
        # Top-level code has no boundary, so $null is a real answer, and the indexer that reads
        # the cache returns $null for a miss as well. Planting $null over a node whose true
        # boundary is F tells the two apart: a hit returns $null, a mistaken rebuild returns F.
        $t = Tree 'function F { if ($a) { 1 } }'
        $n = FirstNode $t 'IfStatementAst'
        Get-PSCxUnitBoundary -Node $n | Out-Null
        $script:PSCxBoundaryCache[$n] = $null
        Get-PSCxUnitBoundary -Node $n | Should-BeNull
    }

    It 'READS the nesting index rather than recomputing it' {
        $t = Tree 'function F { if ($a) { if ($b) { 1 } } }'
        $n = @(Nodes $t 'IfStatementAst')[-1]
        Get-PSCxNesting -Node $n | Out-Null
        $script:PSCxNestingCache[$n] = 42
        Get-PSCxNesting -Node $n | Should-Be 42
        Clear-PSCxAstCache
        Get-PSCxNesting -Node $n | Should-Be 1
    }
}

Describe 'the type index' {
    # The metrics used to ask the tree "give me every node of type X" by walking all of it, once
    # per type, 32 times per file. The pre-order pass that already computes boundary and nesting
    # now records each node's type on the way past, so those 32 walks became 32 dictionary reads.
    #
    # What has to be proved is not that it is faster -- it is that a bucket read returns the same
    # NODES IN THE SAME ORDER as the traversal it replaced, because the rows -Detailed publishes
    # are read top to bottom.

    It 'returns every node of exactly that type, in document order' {
        $t = Tree 'if ($a) { 1 }; if ($b) { 2 }; if ($c) { 3 }'
        $viaIndex = (Get-PSCxNodeByTypeName -Ast $t -TypeName 'IfStatementAst')
        $viaWalk = @(Nodes $t 'IfStatementAst')
        $viaIndex.Count | Should-Be 3
        # Reference equality, pairwise: same nodes, same order. Comparing counts alone would pass
        # for any three ifs in any sequence, which is the half that matters here.
        for ($i = 0; $i -lt $viaWalk.Count; $i++) {
            [object]::ReferenceEquals($viaIndex[$i], $viaWalk[$i]) | Should-BeTrue
        }
    }

    It 'includes the root, which FindAll also returns' {
        # The index loop skips the root for boundary and nesting -- it is seeded separately -- and
        # a bucket that inherited that skip would be a whole-tree query missing one node.
        $t = Tree '$x = 1'
        $roots = (Get-PSCxNodeByTypeName -Ast $t -TypeName 'ScriptBlockAst')
        [object]::ReferenceEquals($roots[0], $t) | Should-BeTrue
    }

    It 'returns an empty result for a type the file does not contain' {
        # Empty, never $null. Every caller is a foreach, and a $null there is a silent zero rather
        # than a visible one.
        $t = Tree '$x = 1'
        (Get-PSCxNodeByTypeName -Ast $t -TypeName 'SwitchStatementAst').Count | Should-Be 0
    }

    It 'resolves a kind against the SUBCLASSES a file holds, not against a list written here' {
        # -is and GetType().Name -eq are different questions, and the collectors mean different
        # ones -- so they are spelled differently rather than assumed equivalent.
        #
        # Today they cannot be told apart by any parse: the only Ast subclass in the vocabulary is
        # BaseCtorInvokeMemberExpressionAst, and PowerShell 7.6 does not surface it through
        # FindAll -- `: base()` chaining produces no findable node at all. That is a fact about
        # the parser, checked here rather than assumed, and it is exactly why the kind query
        # resolves assignability against the types the FILE holds instead of a hard-coded list:
        # the day the parser does surface it, nothing in this module has to change.
        $t = Tree 'class B { B([int]$x) { } }
class D : B { D([int]$x) : base($x) { } }'
        (Get-PSCxNodeByTypeName -Ast $t -TypeName 'BaseCtorInvokeMemberExpressionAst').Count | Should-Be 0
        # The mechanism that WOULD catch it, exercised directly against the real subclass.
        [type[]]$want = [System.Management.Automation.Language.InvokeMemberExpressionAst]
        $sub = [System.Management.Automation.Language.Ast].Assembly.GetType(
            'System.Management.Automation.Language.BaseCtorInvokeMemberExpressionAst')
        Test-PSCxAssignable -Type $want -Candidate $sub | Should-BeTrue
    }

    It 'merges several buckets back into document order' {
        # THE path that a single-type query never reaches. A break and a continue are unrelated
        # types, so asking for both means two buckets -- and concatenating them end to end would
        # group every break before every continue, reordering the rows a reader scans by line.
        $t = Tree 'outer: foreach ($i in 1..3) {
    if ($i -eq 1) { continue outer }
    if ($i -eq 2) { break outer }
    if ($i -eq 3) { continue outer }
}'
        $merged = (Get-PSCxNodeByKind -Ast $t -Type (
                [System.Management.Automation.Language.BreakStatementAst],
                [System.Management.Automation.Language.ContinueStatementAst]))
        $merged.Count | Should-Be 3
        # continue, break, continue -- source order. Bucket order would be break, continue, continue.
        ($merged | ForEach-Object { $_.GetType().Name }) -join ',' |
            Should-Be 'ContinueStatementAst,BreakStatementAst,ContinueStatementAst'
    }

    It 'merges buckets into document order, not its reverse' {
        # The case above reads the same backwards, so a walk numbered downwards sorted it
        # correctly too. This one does not: break, continue, continue reversed is continue first.
        $t = Tree 'outer: foreach ($i in 1..3) {
    if ($i -eq 1) { break outer }
    if ($i -eq 2) { continue outer }
    if ($i -eq 3) { continue outer }
}'
        $merged = (Get-PSCxNodeByKind -Ast $t -Type (
                [System.Management.Automation.Language.BreakStatementAst],
                [System.Management.Automation.Language.ContinueStatementAst]))
        ($merged | ForEach-Object { $_.GetType().Name }) -join ',' |
            Should-Be 'BreakStatementAst,ContinueStatementAst,ContinueStatementAst'
    }

    It 'returns an empty result when no bucket matches a kind' {
        $t = Tree '$x = 1'
        (Get-PSCxNodeByKind -Ast $t -Type ([System.Management.Automation.Language.SwitchStatementAst])).Count |
            Should-Be 0
    }

    It 'REPLACES the buckets when a second tree is indexed' {
        # The failure this caught, before any of these tests existed: boundary and nesting are
        # keyed by node reference, so two trees can share those tables harmlessly. A bucket is
        # keyed by TYPE and has no such protection -- appended to rather than replaced, it hands
        # back the previous file's nodes, and the previous file's line numbers with them.
        $first = Tree 'if ($a) { 1 }'
        (Get-PSCxNodeByTypeName -Ast $first -TypeName 'IfStatementAst').Count | Should-Be 1
        $second = Tree 'if ($b) { 2 }'
        $rows = (Get-PSCxNodeByTypeName -Ast $second -TypeName 'IfStatementAst')
        $rows.Count | Should-Be 1
        [object]::ReferenceEquals($rows[0], (FirstNode $second 'IfStatementAst')) | Should-BeTrue
    }

    It 'READS the kind cache rather than resolving assignability again' {
        # Same argument as the boundary and nesting memos: re-resolving returns the same nodes, so
        # only a planted value distinguishes a cache that hits from one that never does. The key
        # is the joined full names of the types asked for.
        $t = Tree 'if ($a) { 1 }'
        $type = [System.Management.Automation.Language.IfStatementAst]
        Get-PSCxNodeByKind -Ast $t -Type $type | Out-Null
        $script:PSCxKindCache[$type.FullName] = @('planted')
        (Get-PSCxNodeByKind -Ast $t -Type $type)[0] | Should-Be 'planted'
        Clear-PSCxAstCache
        (Get-PSCxNodeByKind -Ast $t -Type $type)[0].GetType().Name | Should-Be 'IfStatementAst'
    }

    It 'keeps every node of the walk once, in the order of the walk' {
        # What puts a merged union back into document order. A container and the node it holds start
        # at one offset, so only the walk itself knows which comes first.
        $t = Tree 'function F { if ($a) { 1 } }; $x.Where({ $_ })'
        Confirm-PSCxAstIndex -Root $t
        $walk = @($t.FindAll({ $true }, $true))
        $walk.Count | Should-BeGreaterThan 10
        $script:PSCxNodeList.Count | Should-Be $walk.Count
        for ($i = 0; $i -lt $walk.Count; $i++) {
            [object]::ReferenceEquals($script:PSCxNodeList[$i], $walk[$i]) | Should-BeTrue -Because "node $i"
        }
    }

    It 'holds nothing of the last file once cleared' {
        # Memory, not correctness: a gate over a large tree must not keep every node it has seen.
        $t = Tree '1 | ForEach-Object { 1 }'
        (Get-PSCxFlowNode -Ast $t).Count | Should-Be 1
        Clear-PSCxAstCache
        $script:PSCxNodeList.Count | Should-Be 0
        $script:PSCxFlowNodeCache | Should-BeNull
    }

    It 'rebuilds when asked about a different tree, and not when asked twice about one' {
        # Confirm- is the idempotent entry point and Initialize- is the rebuild. The split is what
        # lets the bucket readers ask on every query without paying for a walk each time, while
        # the boundary and nesting readers still get the rebuild their own memo tests rely on.
        $first = Tree 'if ($a) { 1 }'
        Confirm-PSCxAstIndex -Root $first
        $script:PSCxTypeNameCache['PlantedTypeAst'] = @('planted')
        Confirm-PSCxAstIndex -Root $first
        (Get-PSCxNodeByTypeName -Ast $first -TypeName 'PlantedTypeAst')[0] | Should-Be 'planted'
        $second = Tree 'if ($b) { 2 }'
        Confirm-PSCxAstIndex -Root $second
        (Get-PSCxNodeByTypeName -Ast $second -TypeName 'PlantedTypeAst').Count | Should-Be 0
    }

    It 'matches a type against itself and against nothing else' {
        [type[]]$want = [System.Management.Automation.Language.IfStatementAst]
        Test-PSCxAssignable -Type $want -Candidate ([System.Management.Automation.Language.IfStatementAst]) |
            Should-BeTrue
        Test-PSCxAssignable -Type $want -Candidate ([System.Management.Automation.Language.SwitchStatementAst]) |
            Should-BeFalse
    }

    It 'matches when ANY of the asked-for types fits' {
        [type[]]$want = [System.Management.Automation.Language.BreakStatementAst],
        [System.Management.Automation.Language.ContinueStatementAst]
        Test-PSCxAssignable -Type $want -Candidate ([System.Management.Automation.Language.ContinueStatementAst]) |
            Should-BeTrue
    }
}

Describe 'Get-PSCxFlowNode' {
    It 'finds the cmdlets and the methods together, in document order, and nothing else' {
        $t = Tree '$x.Where({ $_ }); $x | % { Get-Item $_ }; $x.Add(1); $x.ForEach({ $_ }); $x | Where-Object { $_ }'
        (@(Get-PSCxFlowNode -Ast $t | ForEach-Object { $_ } | ForEach-Object { $_.Extent.StartOffset }) -join ',') |
            Should-Be '0,23,53,78'
    }

    It 'returns an array for none and for one' {
        # -is [array], never .Count, for the reason the lookups below give.
        foreach ($case in @{ Code = 'Get-Item x'; Count = 0 }, @{ Code = '1 | % { 1 }'; Count = 1 }) {
            $t = Tree $case.Code
            foreach ($i in 1, 2) {
                $r = Get-PSCxFlowNode -Ast $t
                $r -is [array] | Should-BeTrue -Because "ask $i of '$($case.Code)'"
                $r.Count | Should-Be $case.Count
            }
        }
    }

    It 'remembers the answer for one tree, and drops it for the next' {
        # The second half is the wrong number: the previous file's calls, scored in this one.
        $first = Tree '1 | % { 1 }'
        Get-PSCxFlowNode -Ast $first | Out-Null
        $script:PSCxFlowNodeCache = @('planted')
        (Get-PSCxFlowNode -Ast $first)[0] | Should-Be 'planted'
        $second = Tree 'if ($x) { 1 }; 1 | Where-Object { 1 }'
        $r = Get-PSCxFlowNode -Ast $second
        $r.Count | Should-Be 1
        $r[0].GetCommandName() | Should-Be 'Where-Object'
    }
}

Describe 'Get-PSCxSelfCallCandidate' {
    # A sieve in front of Test-PSCxSelfCall. What it wrongly lets through costs time; what it wrongly
    # holds back is a recursion nobody counts, so both sides are pinned.
    BeforeAll {
        function script:Candidate { param([string]$Code)
            return (@(Get-PSCxSelfCallCandidate -Ast (Tree $Code) | ForEach-Object { $_.Extent.Text }) -join ' | ')
        }
    }

    It 'lets through <Name>' -ForEach @(
        @{ Name = 'a call to the function'; Code = 'function Get-Thing { Get-Thing }'; Call = 'Get-Thing' }
        @{ Name = 'a call in other capitals'; Code = 'function Get-Thing { GET-thing }'; Call = 'GET-thing' }
        @{ Name = 'a module-qualified, scoped call'; Code = 'function Get-Thing { MyMod\script:Get-Thing }'; Call = 'MyMod\script:Get-Thing' }
        @{ Name = 'a call to a function defined with a scope modifier'; Code = 'function global:Get-Thing { Get-Thing }'; Call = 'Get-Thing' }
        @{ Name = 'a command with no name'; Code = '& $cmd'; Call = '& $cmd' }
        @{ Name = 'a script path'; Code = './Get-Self.ps1 1'; Call = './Get-Self.ps1 1' }
        @{ Name = 'a quoted script path'; Code = "& '.\Get-Self.ps1'"; Call = "& '.\Get-Self.ps1'" }
        @{ Name = 'a variable path written as plain text'; Code = "& '`$PSCommandPath'"; Call = "& '`$PSCommandPath'" }
    ) {
        Candidate $Code | Should-Be $Call
    }

    It 'holds back a command that names no function of the file' {
        # With one kept in the same call, so an empty answer cannot pass.
        Candidate 'function Get-Thing { Get-Item x; Get-Thing; MyMod\Get-Other; a.exe }' | Should-Be 'Get-Thing'
    }

    It 'compares names as -eq does, whatever the culture' {
        # In Turkish, I and i are different letters to a comparison that follows the culture -- the
        # one a hashtable literal can make -- and the call would be held back.
        $before = [cultureinfo]::CurrentCulture
        try {
            [cultureinfo]::CurrentCulture = [cultureinfo]::new('tr-TR')
            Candidate 'function Find-Item { FIND-ITEM }' | Should-Be 'FIND-ITEM'
        }
        finally { [cultureinfo]::CurrentCulture = $before }
    }
}

Describe 'the index lookups return arrays, whatever they found' {
    # -is [array], never .Count: $null.Count is 0 and a single node answers .Count with 1, so a
    # count passes for the wrong answer. Every caller in src/ is a foreach, which forgives $null --
    # a pipeline would not, since `$null | ForEach-Object` runs its body once.
    BeforeAll {
        $script:idx = [System.Management.Automation.Language.Parser]::ParseInput('if ($a) { 1 }', [ref]$null, [ref]$null)
    }

    It 'by type name: empty array for an absent type' {
        $r = Get-PSCxNodeByTypeName -Ast $script:idx -TypeName 'SwitchStatementAst'
        $r -is [array] | Should-BeTrue
        $r.Count | Should-Be 0
    }

    It 'by type name: array of one for a type present once' {
        $r = Get-PSCxNodeByTypeName -Ast $script:idx -TypeName 'IfStatementAst'
        $r -is [array] | Should-BeTrue
        $r.Count | Should-Be 1
    }

    It 'by kind: empty array for an absent kind, asked twice so the cached answer is checked too' {
        foreach ($i in 1, 2) {
            $r = Get-PSCxNodeByKind -Ast $script:idx -Type ([System.Management.Automation.Language.SwitchStatementAst])
            $r -is [array] | Should-BeTrue -Because "ask $i"
            $r.Count | Should-Be 0
        }
    }

    It 'by kind: array of one for a kind present once, asked twice' {
        foreach ($i in 1, 2) {
            $r = Get-PSCxNodeByKind -Ast $script:idx -Type ([System.Management.Automation.Language.IfStatementAst])
            $r -is [array] | Should-BeTrue -Because "ask $i"
            $r.Count | Should-Be 1
        }
    }
}

Describe 'the unit-name memo' {
    It 'gives the same name warm as cold' {
        # A memo is invisible in the output by construction, so the only thing worth pinning is
        # that it cannot CHANGE an answer -- including across the clear that ends every file.
        $t = Tree 'function Outer { function Inner { 1 } }'
        $inner = @(Nodes $t 'FunctionDefinitionAst')[-1]
        $cold = Get-PSCxUnitName -Boundary $inner
        $warm = Get-PSCxUnitName -Boundary $inner
        $warm | Should-Be $cold
        Bare $cold | Should-Be 'Outer/Inner'
        Clear-PSCxAstCache
        Get-PSCxUnitName -Boundary $inner | Should-Be $cold
    }

    It 'READS the name memo rather than rebuilding it' {
        # Same argument as the boundary and nesting memos above: a rebuild returns the same string,
        # so only a planted value tells a memo that hits from one that never does.
        $t = Tree 'function F { 1 }'
        $fn = FirstNode $t 'FunctionDefinitionAst'
        Get-PSCxUnitName -Boundary $fn | Out-Null
        $script:PSCxNameCache[$fn] = 'planted@0'
        Get-PSCxUnitName -Boundary $fn | Should-Be 'planted@0'
        Clear-PSCxAstCache
        Bare (Get-PSCxUnitName -Boundary $fn) | Should-Be 'F'
    }
}
