# The dependency direction between files in src/, as a checked allowlist.
#
# Every other gate here is blind to DIRECTION. A shortcut call from Report.ps1 back into Ast.ps1,
# or from Cognitive.ps1 into Measure-PSComplexity.ps1, reaches full coverage and survives
# self-mutation exactly as a well-layered call does. Nothing fails. The graph is acyclic today
# because nobody has added a shortcut, not because anything would catch one.
#
# This file was deliberately NOT written while the graph had no interior node: with five files
# and every arrow pointing at a sink, a cycle was not reachable and an allowlist would have been
# ceremony. The condition for revisiting was recorded in advance -- a module that both exported
# commands consume, living in its own file -- and src/Report.ps1 met it.
#
# Two things this test does NOT have to work around, unlike another project's version:
#
#   - src/ contains no here-strings, so there is no code the parser cannot see.
#   - src/ dispatches nothing through a variable (`& $fn`), so every callee is resolvable.
#
# Both are worth re-checking if either ever appears, because each one hides an edge in a way
# that looks exactly like not having one.

BeforeAll {
    $script:srcDir = Join-Path (Split-Path -Parent $PSScriptRoot) 'src'

    # One entry per file-to-file RELATIONSHIP, not per call site. Adding a call between two files
    # that already have an edge is free; adding the first one is a decision.
    $script:allowedEdges = @(
        # Path.ps1 says what a file is called, whoever wrote its name, and reaches only Link.ps1. Every file
        # that takes a path in from outside asks it, so that two of them cannot spell one file two ways.
        'AnalyzerRule.ps1 -> Path.ps1'
        'BaselineFile.ps1 -> Path.ps1'
        'Change.ps1 -> Path.ps1'
        'Diff.ps1 -> Path.ps1'
        'Markdown.ps1 -> Path.ps1'
        'Measure-PSComplexity.ps1 -> Path.ps1'
        'Scan.ps1 -> Path.ps1'

        # src/shared is the same in PSMutant, so it reaches nothing outside itself. Link.ps1 says where a
        # path really leads; Document.ps1 writes every file, and a file name as a URI.
        'Change.ps1 -> Link.ps1'
        'Path.ps1 -> Link.ps1'
        'BaselineFile.ps1 -> Document.ps1'
        'Markdown.ps1 -> Document.ps1'
        'Measure-PSComplexity.ps1 -> Document.ps1'
        'Report.ps1 -> Document.ps1'

        # Ast.ps1 is the shared foundation: which units exist, which one owns a node, how deeply
        # it is nested. Both metrics ask it those questions and it asks them nothing back. This
        # arrow must never reverse -- an Ast layer that knew what a cognitive point was would
        # make the metric impossible to change without changing discovery.
        'Cognitive.ps1 -> Ast.ps1'
        'Cyclomatic.ps1 -> Ast.ps1'

        # The scan turns paths into measured units, so it is the one thing that talks to all
        # three metric files. It used to be part of the composition root; splitting it out moved
        # these three edges down a level, which is the shape the layout always described.
        'Scan.ps1 -> Ast.ps1'
        'Scan.ps1 -> Cognitive.ps1'
        'Scan.ps1 -> Cyclomatic.ps1'
        # Lines of code (#166) is a measurement too, and the scan is what hands it the tokens and
        # unit spans. Size.ps1 reaches nothing: it reads tokens and offsets only.
        'Scan.ps1 -> Size.ps1'
        # Acceptances written in the code (#165) are read where the text, the tokens and the unit
        # lines are all at hand. InlineAccept.ps1 reaches nothing: it reads tokens and a table.
        'Scan.ps1 -> InlineAccept.ps1'
        # Changed lines from a diff (#168), applied where the unit spans are at hand. Diff.ps1
        # reads text and a span table, and reaches only the reading of a name git quoted.
        'Scan.ps1 -> Diff.ps1'
        # Which files a run is about. Change.ps1 reads the diff and answers the walk's questions; it never
        # scans, so nothing about the walk may move into it.
        'Change.ps1 -> Diff.ps1'
        'Scan.ps1 -> Change.ps1'

        # The composition root. It owns most of the graph on purpose: it is wiring, so it is
        # allowed to know about everything, and nothing is allowed to know about it. It no longer
        # reaches a metric directly -- it asks the scan.
        'Measure-PSComplexity.ps1 -> Scan.ps1'
        # Only to read -ChangedFile and -ChangedDiff, which are refused before any scan starts.
        'Measure-PSComplexity.ps1 -> Change.ps1'

        # Serialisation is downstream of measurement and must stay a sink. A report layer that
        # reached back into Ast.ps1 or a metric would be deciding what a number MEANS while
        # claiming only to write it down -- and the report is the artefact a consumer trusts.
        'BaselineFile.ps1 -> Policy.ps1'
        'BaselineFile.ps1 -> Report.ps1'
        'Measure-PSComplexity.ps1 -> BaselineFile.ps1'
        'Measure-PSComplexity.ps1 -> Policy.ps1'
        'Measure-PSComplexity.ps1 -> Report.ps1'

        # The config (#164), split as the baseline is: Config.ps1 decides what a config means and
        # reaches only the path spelling, so an acceptance it resolves names a File exactly
        # as a record does; ConfigFile.ps1 finds and reads the file. Neither knows the gate.
        'Config.ps1 -> Path.ps1'
        'ConfigFile.ps1 -> Config.ps1'
        'ConfigFile.ps1 -> Report.ps1'
        'ConfigFile.ps1 -> Path.ps1'
        'Measure-PSComplexity.ps1 -> Config.ps1'
        'Measure-PSComplexity.ps1 -> ConfigFile.ps1'

        # The Markdown summary (#167) renders what the scan and the gate already decided. It keys
        # units as the policy does, so a comparison and an acceptance agree on "the same unit",
        # and leaves reading and writing files to Report.ps1.
        'Markdown.ps1 -> Policy.ps1'
        'Markdown.ps1 -> Report.ps1'
        'Measure-PSComplexity.ps1 -> Markdown.ps1'

        # The editor rule (#163) is a second composition root beside the commands: it reaches what
        # the gate reaches -- the scan, the config, the policy and the baseline file -- to give one
        # file the gate's verdict, and nothing reaches it but rules/PSComplexity.Rules.psm1.
        'AnalyzerRule.ps1 -> BaselineFile.ps1'
        'AnalyzerRule.ps1 -> Config.ps1'
        'AnalyzerRule.ps1 -> ConfigFile.ps1'
        'AnalyzerRule.ps1 -> Policy.ps1'
        'AnalyzerRule.ps1 -> Report.ps1'
        'AnalyzerRule.ps1 -> Scan.ps1'
        # Whether the config excludes the file.
        'AnalyzerRule.ps1 -> Change.ps1'
    )

    function Get-SrcAst {
        $out = @{}
        foreach ($f in Get-ChildItem $script:srcDir -Filter *.ps1 -Recurse) {
            $out[$f.Name] = [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$null)
        }
        return $out
    }

    function Get-FileEdge {
        param($Asts)
        # Which file defines each function, then which file calls it. A call inside the file
        # that defines it is not an edge.
        $definedBy = @{}
        foreach ($name in $Asts.Keys) {
            foreach ($fn in $Asts[$name].FindAll({ param($n)
                        $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
                $definedBy[$fn.Name] = $name
            }
        }
        $edges = [System.Collections.Generic.HashSet[string]]::new()
        foreach ($name in $Asts.Keys) {
            foreach ($c in $Asts[$name].FindAll({ param($n)
                        $n -is [System.Management.Automation.Language.CommandAst] }, $true)) {
                $called = $c.GetCommandName()
                if ($called -and $definedBy.ContainsKey($called) -and $definedBy[$called] -ne $name) {
                    [void]$edges.Add("$name -> $($definedBy[$called])")
                }
            }
        }
        return $edges
    }
}

Describe 'the dependency graph in src/' {
    It 'has no file-to-file edge that is not declared' {
        # The message names the offender rather than reporting a count, because the useful
        # question on a red build is "which edge did I add", and the answer is either "add it to
        # the list deliberately" or "that call belongs somewhere else".
        $undeclared = @((Get-FileEdge -Asts (Get-SrcAst)) | Where-Object { $_ -notin $script:allowedEdges })
        ($undeclared -join '; ') | Should-Be ''
    }

    It 'declares no edge that no longer exists' {
        # The other direction, and it matters for the same reason a stale acceptance does: a list
        # describing relationships the code dropped is a document nobody can trust, and it
        # silently readmits an edge later.
        $actual = Get-FileEdge -Asts (Get-SrcAst)
        $stale = @($script:allowedEdges | Where-Object { $_ -notin $actual })
        ($stale -join '; ') | Should-Be ''
    }

    It 'is acyclic' {
        # The property the allowlist protects, and one the allowlist alone cannot give: two edges
        # each reasonable on their own review make a cycle between them, and nobody reviewing the
        # second is looking at the first.
        $edges = Get-FileEdge -Asts (Get-SrcAst)
        $out = @{}
        foreach ($e in $edges) {
            $parts = $e -split ' -> '
            if (-not $out.ContainsKey($parts[0])) { $out[$parts[0]] = [System.Collections.Generic.List[string]]::new() }
            $out[$parts[0]].Add($parts[1])
        }
        # Repeatedly drop files that depend on nothing still present. Anything left when no more
        # can be dropped is inside a cycle.
        $remaining = [System.Collections.Generic.List[string]]::new()
        (Get-SrcAst).Keys | ForEach-Object { $remaining.Add($_) }
        $progress = $true
        while ($progress) {
            $progress = $false
            foreach ($file in @($remaining)) {
                $deps = @()
                if ($out.ContainsKey($file)) { $deps = @($out[$file] | Where-Object { $remaining -contains $_ }) }
                if ($deps.Count -eq 0) {
                    [void]$remaining.Remove($file)
                    $progress = $true
                }
            }
        }
        ($remaining -join ', ') | Should-Be ''
    }

    It 'keeps Report.ps1 a sink, but for the writing of a document' {
        # Stated separately from the allowlist because it is the reason this file exists now. The
        # allowlist would permit a Report.ps1 edge the moment somebody added one and updated the
        # list; this says the direction is a design decision, not a bookkeeping entry.
        #
        # A serialiser that reached back into measurement would be deciding what a number means
        # while claiming only to write it down.
        $fromReport = @((Get-FileEdge -Asts (Get-SrcAst)) | Where-Object { $_ -like 'Report.ps1 -> *' })
        ($fromReport -join '; ') | Should-Be 'Report.ps1 -> Document.ps1'
    }
}

Describe 'module state in src/' {
    BeforeAll {
        function Test-SharedTarget {
            # Whether writing to this expression changes a $script: or $global: variable: the
            # variable itself, or an element or member of it, however deep. The KEY of an index is
            # only read, so it is not followed.
            param($Expression)
            $e = $Expression
            while ($e) {
                $e = switch ($e.GetType().Name) {
                    'VariableExpressionAst' { return $e.VariablePath.IsScript -or $e.VariablePath.IsGlobal }
                    'ArrayLiteralAst' { return @($e.Elements | Where-Object { Test-SharedTarget $_ }).Count -gt 0 }
                    'IndexExpressionAst' { $e.Target }
                    { $_ -in 'MemberExpressionAst', 'InvokeMemberExpressionAst' } { $e.Expression }
                    { $_ -in 'ConvertExpressionAst', 'AttributedExpressionAst' } { $e.Child }
                    'ParenExpressionAst' { $e.Pipeline.GetPureExpression() }
                    # $( ) and @( ) hand out what their statements give, the same object and not a copy.
                    { $_ -in 'SubExpressionAst', 'ArrayExpressionAst' } {
                        return @($e.SubExpression.Statements | Where-Object {
                                $_ -is [System.Management.Automation.Language.PipelineBaseAst] -and (Test-SharedTarget $_.GetPureExpression())
                            }).Count -gt 0
                    }
                    default { $null }
                }
            }
            return $false
        }

        function Test-SharedCommand {
            # A command that can set a variable by NAME: the *-Variable cmdlets, the variable drive,
            # and a common parameter such as -OutVariable given a scoped name. Get-Variable only reads,
            # but the object it returns can be written to, and through a variable nothing here sees that.
            param($Command)
            if ($Command.GetCommandName() -match '^((Set|New|Clear|Remove|Get)-Variable|sv|nv|set|clv|rv|gv)$') { return $true }
            return @($Command.CommandElements | Where-Object { $_.Extent.Text -match '^["'']?(variable:|\+?(script|global):)' }).Count -gt 0
        }

        function Get-SharedWrite {
            # The text of everything inside a function that writes a $script: or $global: variable.
            #
            # A method call counts as a write unless it is listed as one that only reads: Add, Clear
            # and Remove change what they are called on, and a list of those would miss the next one.
            #
            # What it cannot see is a write through another name: `$c = $script:X; $c[$k] = 1`
            # changes the same table, and following a value through variables and calls is more than
            # reading the tree can do.
            param($Ast)
            $readOnly = 'Match', 'Matches', 'Contains', 'ContainsKey'
            foreach ($f in $Ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
                foreach ($n in $f.FindAll({ $true }, $true)) {
                    $writes = switch ($n.GetType().Name) {
                        'AssignmentStatementAst' { Test-SharedTarget $n.Left }
                        'ForEachStatementAst' { Test-SharedTarget $n.Variable }
                        'UnaryExpressionAst' { ($n.TokenKind -match '^(Postfix)?(PlusPlus|MinusMinus)$') -and (Test-SharedTarget $n.Child) }
                        'ConvertExpressionAst' { ($n.Type.TypeName.Name -eq 'ref') -and (Test-SharedTarget $n.Child) }
                        'InvokeMemberExpressionAst' { ($n.Member.Extent.Text -notin $readOnly) -and (Test-SharedTarget $n.Expression) }
                        'MemberExpressionAst' { $n.Member.Extent.Text -eq 'PSVariable' }
                        'CommandAst' { Test-SharedCommand $n }
                        default { $false }
                    }
                    if ($writes) { $n.Extent.Text }
                }
            }
        }
    }

    It 'never reads a $script: variable from the file that did not write it' {
        # Locality: a constant one file writes while another reads leaves neither readable on its
        # own, and it is an edge no call-graph check can see. The another project had two such
        # reads and removed them in opposite directions -- one default moved to its reader, the
        # other stayed and its resolver came to it. This is what stops a third appearing here.
        $asts = Get-SrcAst
        $writtenIn = @{}
        foreach ($name in $asts.Keys) {
            foreach ($a in $asts[$name].FindAll({ param($n)
                        $n -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true)) {
                if ($a.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and
                    $a.Left.VariablePath.UserPath -like 'script:*') {
                    $writtenIn[$a.Left.VariablePath.UserPath] = $name
                }
            }
        }
        $foreign = foreach ($name in $asts.Keys) {
            foreach ($v in $asts[$name].FindAll({ param($n)
                        $n -is [System.Management.Automation.Language.VariableExpressionAst] }, $true)) {
                $path = $v.VariablePath.UserPath
                if ($path -like 'script:*' -and $writtenIn.ContainsKey($path) -and $writtenIn[$path] -ne $name) {
                    "$name reads `$$path from $($writtenIn[$path])"
                }
            }
        }
        (@($foreign) -join '; ') | Should-Be ''
    }

    It 'is set when the module loads, and never written by a function' {
        # What a function leaves in the module is there for the next file and the next run, and has
        # to be emptied by somebody who remembers. State of one file goes in the object
        # Get-PSCxFileIndex makes; a $script: value is a constant.
        $asts = Get-SrcAst
        (@(foreach ($name in $asts.Keys) { Get-SharedWrite $asts[$name] | ForEach-Object { "$name writes $_" } }) -join '; ') | Should-Be ''
    }

    It 'is caught when a function writes it as <Code>' -ForEach @(
        @{ Code = '$script:X = 1' }
        @{ Code = '${script:X} = 1' }
        @{ Code = '$global:X = 1' }
        @{ Code = '[int]$script:X = 1' }
        @{ Code = '$a, $script:X = 1, 2' }
        @{ Code = '$script:X += 1' }
        @{ Code = '$script:X ??= 1' }
        @{ Code = '$script:X[$k] = 1' }
        @{ Code = '$script:X.Count = 1' }
        @{ Code = '$script:X.Deep[0].Name = 1' }
        @{ Code = '($script:X).Name = 1' }
        @{ Code = '$($script:X).a = 2' }
        @{ Code = '$($script:X).Add($k, 1)' }
        @{ Code = '@($script:X)[0].a = 2' }
        @{ Code = '$($a; ($script:X)).a = 2' }
        @{ Code = '$script:X++' }
        @{ Code = '--$script:X' }
        @{ Code = '$script:X[$k]++' }
        @{ Code = '$script:X.Add($k, 1)' }
        @{ Code = '$script:X[$k].Add(1)' }
        @{ Code = '$t.TryGetValue($k, [ref]$script:X)' }
        @{ Code = 'foreach ($script:X in 1) { }' }
        @{ Code = 'Set-Variable -Name X -Value 1 -Scope Script' }
        @{ Code = 'New-Variable X 1 -Scope 1' }
        @{ Code = 'sv X 1 -Scope Script' }
        @{ Code = '(Get-Variable X -Scope Script).Value = 1' }
        @{ Code = '$v = Get-Variable X -Scope Script' }
        @{ Code = 'Set-Item variable:script:X 1' }
        @{ Code = 'Get-Item . -OutVariable script:X' }
        @{ Code = 'Get-Item . -OutVariable +global:X' }
        @{ Code = '$ExecutionContext.SessionState.PSVariable.Set("script:X", 1)' }
    ) {
        $tree = [System.Management.Automation.Language.Parser]::ParseInput("function F { $Code }", [ref]$null, [ref]$null)
        @(Get-SharedWrite $tree).Count | Should-BeGreaterThan 0
    }

    It 'is left alone when it is <Name>' -ForEach @(
        @{ Name = 'set outside a function'; Code = '$script:X = @{}; $script:X[1] = 2; $script:X.Add(3, 4)' }
        @{ Name = 'read, indexed or matched with'; Code = 'function F { $a = $script:X; $a = $script:X[$k].Name; $script:X.Match($t) }' }
        @{ Name = 'asked what it holds'; Code = 'function F { $script:X.Contains(1); $script:X.ContainsKey(1); $script:X[$k].Contains(1) }' }
        @{ Name = 'read inside $( ) or @( )'; Code = 'function F { $a = $($script:X).b; $a = @($script:X)[0]; $($b; $c).d = $script:X }' }
        @{ Name = 'the key of a local table'; Code = 'function F { $a[$script:X] = 1; $a[$script:X]++; $a.Add($script:X) }' }
    ) {
        $tree = [System.Management.Automation.Language.Parser]::ParseInput($Code, [ref]$null, [ref]$null)
        (@(Get-SharedWrite $tree) -join '; ') | Should-Be ''
    }
}

Describe 'what keeps the two compatibility gates independent' {
    It 'names no Pester command anywhere in src/' {
        # The two compatibility gates vary one axis each and neither varies both.
        # Test-PSCxPowerShellCompatibility.ps1 asserts DIRECTLY rather than through Pester, and
        # Test-PSCxPesterCompatibility.ps1 varies Pester while holding PowerShell fixed. Both rest
        # on a single property of this module: it never calls Pester, so "works under Pester N" and
        # "works on PowerShell M" cannot interact through our code, and the product of the two
        # matrices -- 72 combinations -- is redundant rather than merely expensive.
        #
        # The day src/ calls a Pester command, that stops being true and the product becomes real
        # work. Nothing else would say so: both gates would keep passing, because each one holds
        # the other axis still. This assertion is the whole reason the cheap arrangement is honest.
        $pester = @((Get-Module Pester).ExportedCommands.Keys)
        # Read from the loaded Pester rather than written out here, so the list cannot go stale as
        # Pester grows. Asserted non-empty first: an empty set makes every file below pass, which
        # is the vacuous green this file exists to refuse.
        $pester.Count | Should-BeGreaterThan 20

        # Parsed, not grepped. "Pester" appears in the prose of several headers, and a comment
        # naming a command is not a call -- the distinction this test turns on.
        $srcDir = Join-Path (Split-Path -Parent $PSScriptRoot) 'src'
        $calls = foreach ($f in Get-ChildItem -LiteralPath $srcDir -Filter *.ps1 -Recurse) {
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$null)
            foreach ($c in $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] }, $true)) {
                $name = $c.GetCommandName()
                if ($name -and $pester -contains $name) { "$($f.Name): $name" }
            }
        }
        (@($calls) -join '; ') | Should-Be ''
    }
}

# Deliberately not here: a "one Write-Host" assertion like that project's. That project excludes
# PSAvoidUsingWriteHost repo-wide because its gate scripts print for a living, so a test is the
# only thing that can hold the line. Here the rule is NOT excluded and src/ contains no
# Write-Host at all, so PSScriptAnalyzer already fails the build -- and a second gate over the
# same property is one more thing to keep in step for no extra coverage.
