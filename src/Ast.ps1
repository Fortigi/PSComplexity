<#
.SYNOPSIS
    Shared AST helpers for PSComplexity: unit discovery, nearest-unit attribution,
    and nesting-depth computation.

.DESCRIPTION
    A "unit" is anything that owns a body and is gated on its own:

      * a function/filter                -> 'name@line'
      * a class method or constructor    -> 'Class.Member@line'
      * an initialised class property    -> 'Class.Property@line'
      * one synthetic '<script-body>' per file, for top-level code

    Every increment is attributed to the nearest enclosing unit, so nested functions
    -- and methods of a class declared inside a function -- are measured independently.

    Class members are units because the gate is per-unit: folding a class's methods
    into the enclosing scope either hides a genuinely complex method inside a large
    total, or inflates a script body that is itself fine. A property INITIALISER is
    its own unit for the same reason and at the same granularity as a method: it is
    code that runs (at construction), it is not top-level code, and naming the
    property is what lets a gate point at the thing to fix. A property with no
    initialiser has no body and so is not a unit.

    Nesting depth (used by cognitive complexity) counts the flow-structuring ancestors
    between a node and its enclosing unit -- if/loops/switch/catch/trap/ternary AND
    nested script-block lambdas (e.g. a ForEach-Object body). That mirrors SonarSource's
    B3 nesting-level rule, where nested functions/lambdas raise the nesting level.
#>

# Ancestor types that raise the cognitive nesting level (B3).
$script:PSCxNestingTypes = @(
    'IfStatementAst', 'ForEachStatementAst', 'ForStatementAst', 'WhileStatementAst',
    'DoWhileStatementAst', 'DoUntilStatementAst', 'SwitchStatementAst',
    'CatchClauseAst', 'TrapStatementAst', 'TernaryExpressionAst', 'ScriptBlockExpressionAst'
)

# Ancestor types that OWN a body: the walk up stops here, both for attribution and
# for nesting. A method body bounds its contents exactly as a function body does.
# Cmdlets that ARE control flow in PowerShell, with their aliases. ForEach-Object is the
# language's second loop and Where-Object its second conditional; a body written with them
# branches exactly as much as the keyword form, so scoring it lower rewards a rewrite that
# changes nothing a reader would call a decomposition.
#
# `foreach` and `where` appear here as ALIASES: the keyword forms parse to
# ForEachStatementAst and a filter script block, never to a CommandAst, so a CommandAst
# carrying those names can only be the alias.
#
# With a module in front, only these two (#293). An alias belongs to no module, so `Module\%` runs
# nothing, and with any other module in front it is somebody else's command.
$script:PSCxFlowCommands = @(
    'ForEach-Object', 'foreach', '%', 'Microsoft.PowerShell.Core\ForEach-Object',
    'Where-Object', 'where', '?', 'Microsoft.PowerShell.Core\Where-Object'
)

# The same two, written as the intrinsic methods every object carries: `$x.ForEach({ })` and
# `$x.Where({ })` take a script block exactly as the cmdlets do and branch exactly as much, so
# scoring them lower made the method form a cheaper spelling of the same logic (#159).
$script:PSCxFlowMethods = @('ForEach', 'Where')

$script:PSCxUnitBoundaryTypes = @(
    # FunctionMemberAst is unreachable TODAY and kept on purpose. Every usage of this list walks
    # UP the parent chain, and PowerShell wraps a class member's body in its own
    # FunctionDefinitionAst -- verified across methods, constructors, static constructors, static
    # and hidden members, overrides, and an empty body. So the body is always met first, and
    # Resolve-PSCxUnitBoundary maps it back to the member without consulting this list at all.
    #
    # It stays because the failure modes are not symmetric. If PowerShell ever produced a member
    # without that inner node, keeping the entry costs nothing and removing it would silently
    # attribute the member's decisions to the script body -- a wrong number, which is the one
    # thing this module must not produce. The invariant it leans on is pinned by a test, so the
    # day it stops holding is a red suite rather than a quiet re-attribution.
    'FunctionDefinitionAst', 'FunctionMemberAst', 'PropertyMemberAst'
)

# The same two vocabularies as lookup tables, built once at load. The lists above stay as the
# declaration -- they carry the reasons, and the vocabulary test reads them -- but the INDEX
# consults them once per node over a whole tree, so how it asks matters.
#
# A hashtable read, not HashSet.Contains: PowerShell reaches an INDEXER through a fast path, and
# a .NET METHOD through its general binder, which costs several microseconds a call (#154).
# Case-insensitive like every hashtable literal, which is harmless here: no two Ast type names
# differ only in case.
$script:PSCxNestingTypeIndex = @{}
foreach ($t in $script:PSCxNestingTypes) { $script:PSCxNestingTypeIndex[$t] = $true }
$script:PSCxUnitBoundaryTypeIndex = @{}
foreach ($t in $script:PSCxUnitBoundaryTypes) { $script:PSCxUnitBoundaryTypeIndex[$t] = $true }


# Object.GetType as a delegate, so grouping a file's nodes by type runs no PowerShell per node.
$script:PSCxGetType = [System.Delegate]::CreateDelegate(
    [System.Func[System.Management.Automation.Language.Ast, type]], [object].GetMethod('GetType'))

# A function's scope modifier, which says where it is defined and not which function it is (#158):
# `function global:Get-Fact` and its call `Get-Fact` are one function, and adding the modifier must
# not rename the unit, which is its baseline and acceptance key. The unit name and recursion both
# strip it, and must agree. An operator rather than a helper, because recursion applies it once per
# COMMAND: two helper calls there tripled that collector's time, about 60ms on a 28k-node file.
$script:PSCxScopeModifierPattern = '^(global|script|local|private):'

# A module qualifier on a call, `MyMod\Get-Fact`: ONE segment before a backslash, and nothing that
# reads as a path. Recursion and the sieve in front of it both strip it, and must agree.
$script:PSCxModuleQualifierPattern = '^[^\\/:.~][^\\/:]*\\'

function Get-PSCxFileIndex {
    # Everything the metrics look up about ONE parsed file. The caller builds it once per file and
    # passes it along, so nothing about a file outlives its measurement and no lookup can answer
    # with the nodes of another file.
    #
    #   Node        every node, in document order
    #   ByType      the same nodes, bucketed by runtime type
    #   ByTypeName  the same buckets, under the type's exact name
    #   Boundary    node -> its enclosing unit, $null for top-level code
    #   Nesting     node -> its nesting depth
    #   UnitName    unit -> its qualified name
    #   FlowNode    the control-flow calls, or $null until a metric asks
    #
    # The first three are complete here; the rest are filled in as the metrics ask.
    #
    # Buckets by type and by name are two spellings of one question, kept apart on purpose: -is and
    # GetType().Name -eq differ the moment a construct gains a subclass, and
    # InvokeMemberExpressionAst already has one.
    #
    # The node tables are keyed on the node OBJECT: two nodes with identical content are different
    # nodes and must not collide. The default comparer already gives that, and passing one
    # explicitly is what NOT to do here. Ast overrides neither Equals nor GetHashCode, so
    # EqualityComparer<object>.Default is identity; naming ReferenceEqualityComparer to say so costs
    # a .NET 5 type and raises this module's floor from PowerShell 7.0 to 7.1 in exchange for
    # nothing. tests/Ast.Tests.ps1 pins the assumption with two structurally identical functions that
    # must stay apart -- if Ast ever gains value equality, that test is what fails.
    #
    # Not a line of PowerShell runs per NODE here, and that is what makes it cheap: a script block
    # as the predicate, or a loop over the result, costs microseconds each time, and a file has far
    # more nodes than any metric asks about. So FindAll and ToLookup are both handed .NET methods.
    #
    # Get-, not New-, for the reason Get-PSCxUnitRecord gives.
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Ast)
    # HashSet.Add is the predicate because it answers True for a node it has not seen, and FindAll
    # offers each node once -- so it accepts every one.
    $seen = [System.Collections.Generic.HashSet[System.Management.Automation.Language.Ast]]::new()
    $accept = [System.Delegate]::CreateDelegate([System.Func[System.Management.Automation.Language.Ast, bool]], $seen, 'Add')
    $nodes = [System.Linq.Enumerable]::ToArray($Ast.FindAll($accept, $true))
    $byType = [System.Collections.Generic.Dictionary[type, object]]::new()
    $byTypeName = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::Ordinal)
    # A lookup keeps each group in source order, which is document order -- the order every query
    # and -Detailed rely on.
    foreach ($group in [System.Linq.Enumerable]::ToLookup($nodes, $script:PSCxGetType)) {
        $byType[$group.Key] = $group
        $byTypeName[$group.Key.Name] = $group
    }
    return [pscustomobject]@{
        Node       = $nodes
        ByType     = $byType
        ByTypeName = $byTypeName
        Boundary   = [System.Collections.Generic.Dictionary[object, object]]::new()
        Nesting    = [System.Collections.Generic.Dictionary[object, object]]::new()
        UnitName   = [System.Collections.Generic.Dictionary[object, object]]::new()
        FlowNode   = $null
    }
}

function Initialize-PSCxNodePlace {
    # Record the enclosing unit and the nesting depth of a node, and of every ancestor that has
    # none recorded yet. Both are defined against a node's PARENT:
    #
    #   boundary(n) = parent is a body owner ? resolve(parent) : boundary(parent)
    #   nesting(n)  = parent is a body owner ? 0 : nesting(parent) + (parent raises nesting ? 1 : 0)
    #
    # So it goes UP only to collect the ancestors, as far as the first one already known, and then
    # works the answers out on the way DOWN. Working them out on the way up is wrong in a way small
    # fixtures do not show: boundaries along a chain are equal, but depths decrease going up, so
    # every node passed is recorded one too high -- cognitive 200 where the answer was 20100.
    #
    # Only for nodes a metric asks about, which is a small part of a file. Each is worked out once,
    # so the total is linear however deep the file nests, and a stack rather than a recursion cannot
    # overflow on one.
    #
    # A constructor's base() call needs no case of its own: FindAll never returns that call, but the
    # Parent chain runs through it, so its arguments reach their constructor like any other code.
    [OutputType([void])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Index, [Parameter(Mandatory)] $Node)
    $boundary = $Index.Boundary
    $nesting = $Index.Nesting
    $chain = [System.Collections.Generic.Stack[object]]::new()
    for ($p = $Node; $null -ne $p -and $null -eq $nesting[$p]; $p = $p.Parent) { $chain.Push($p) }
    foreach ($n in $chain) {
        $p = $n.Parent
        # The root: top-level code, at no depth.
        if ($null -eq $p) {
            $boundary[$n] = $null
            $nesting[$n] = 0
            continue
        }
        $parentType = $p.GetType().Name
        if ($script:PSCxUnitBoundaryTypeIndex[$parentType]) {
            $boundary[$n] = Resolve-PSCxUnitBoundary -Boundary $p
            $nesting[$n] = 0
            continue
        }
        $boundary[$n] = $boundary[$p]
        $raises = $script:PSCxNestingTypeIndex[$parentType] ? 1 : 0
        $nesting[$n] = $nesting[$p] + $raises
    }
}

function Resolve-PSCxUnitBoundary {
    # A class method's body is itself a FunctionDefinitionAst, nested inside the
    # FunctionMemberAst. Both are body owners, so without this the same method is
    # discovered twice -- once unqualified. The MEMBER is the unit: it is the node
    # that knows the class name.
    [OutputType([System.Management.Automation.Language.Ast])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Boundary)
    if ($Boundary -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
        $Boundary.Parent -is [System.Management.Automation.Language.FunctionMemberAst]) {
        return $Boundary.Parent
    }
    return $Boundary
}

function Get-PSCxUnitBoundary {
    # Nearest enclosing body-owner, or $null for top-level code.
    #
    # A read of what Initialize-PSCxNodePlace recorded, which is asked on a miss. There is deliberately no
    # second implementation: two ways to answer one question is how they come to disagree.
    [OutputType([System.Management.Automation.Language.Ast])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Index, [Parameter(Mandatory)] $Node)
    # An indexer, not TryGetValue with a [ref]: every scoring row reaches this, and the [ref] form
    # costs 17us a call against well under 1us (#155). The DEPTH says whether the node is known,
    # because a boundary can be $null -- top-level code has none -- and a depth never is.
    if ($null -eq $Index.Nesting[$Node]) { Initialize-PSCxNodePlace -Index $Index -Node $Node }
    return $Index.Boundary[$Node]
}

function Get-PSCxDisplayName {
    # Map ordered unit keys to the names a caller sees, disambiguating repeats.
    #
    # Qualification makes a nested unit distinct from one of the same name elsewhere, but it
    # cannot separate two units with the SAME name in the SAME scope -- two overloads, or a
    # function defined twice. Those still read alike, so a baseline keyed on the name merges
    # them. An ordinal is appended to every member of such a group, first one included: were
    # only the second suffixed, adding an overload would silently rename the first.
    [OutputType([hashtable])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] [AllowEmptyCollection()] [string[]]$OrderedKeys)
    $bare = @{}
    foreach ($k in $OrderedKeys) {
        $n = $k -replace '@\d+$', ''
        $bare[$k] = $n
    }
    $counts = @{}
    foreach ($k in $OrderedKeys) { $counts[$bare[$k]] = 1 + [int]$counts[$bare[$k]] }
    $seen = @{}
    $out = @{}
    foreach ($k in $OrderedKeys) {
        $n = $bare[$k]
        if ($counts[$n] -gt 1) {
            $seen[$n] = 1 + [int]$seen[$n]
            $out[$k] = '{0}#{1}' -f $n, $seen[$n]
        }
        else { $out[$k] = $n }
    }
    return $out
}

function Get-PSCxUnitOwnName {
    # A unit's own name, unqualified: 'Get-Thing' for a function, 'Class.Member' for a class
    # member (whose Parent is the TypeDefinitionAst carrying the class name). A constructor is
    # named after its class, so it reads 'Order.Order'. A function's scope modifier is dropped.
    [OutputType([string])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Boundary)
    if ($Boundary -is [System.Management.Automation.Language.FunctionDefinitionAst]) {
        return $Boundary.Name -replace $script:PSCxScopeModifierPattern, ''
    }
    return '{0}.{1}' -f $Boundary.Parent.Name, $Boundary.Name
}

function Get-PSCxUnitName {
    # The qualified unit name plus the extent's start offset: 'Outer/Inner@412'.
    #
    # QUALIFIED, because a bare name is not unique. `Get-Inner` defined inside `Get-OuterA`
    # and again inside `Get-OuterB` produced two rows both reading `Get-Inner`, so anything
    # keying on the name -- a committed baseline, a per-file report -- silently merged two
    # different units. Class members were already qualified for exactly this reason; nested
    # functions were not, and the promise that the qualification extends to "any per-unit
    # baseline built from it" was true only for the half that had it.
    #
    # SUFFIXED WITH THE OFFSET, not the line, because a line is not unique either: two
    # overloads written on one physical line shared a key and had their scores ADDED, so the
    # file reported a single unit that exists nowhere in the source. An offset is unique per
    # node however the source is laid out. The reported Line is recorded separately and is
    # display data.
    [OutputType([string])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Index, [Parameter(Mandatory)] $Boundary)
    # Memoised on the boundary NODE, because this is a pure function of it and the metrics ask for
    # the same handful of names thousands of times: measured on a 200-function file, 4200 calls
    # produced 200 distinct names. Every collector calls Get-PSCxUnitKey once per matched node,
    # and each of those rebuilds a list, walks to the root and formats a string to arrive back at
    # a name the last node in the same unit already produced.
    #
    # An indexer: a name is never $null, so $null is the miss (#155).
    $cachedName = $Index.UnitName[$Boundary]
    if ($null -ne $cachedName) { return [string]$cachedName }
    $parts = [System.Collections.Generic.List[string]]::new()
    $parts.Add((Get-PSCxUnitOwnName -Boundary $Boundary))
    # Walk out through every enclosing unit. Resolve each one first: a class method's body is
    # itself a FunctionDefinitionAst inside the FunctionMemberAst, so an unresolved walk
    # would name the same method twice.
    $seen = Resolve-PSCxUnitBoundary -Boundary $Boundary
    $p = $Boundary.Parent
    while ($p) {
        if ($script:PSCxUnitBoundaryTypeIndex[$p.GetType().Name]) {
            $outer = Resolve-PSCxUnitBoundary -Boundary $p
            if (-not [object]::ReferenceEquals($outer, $seen)) {
                $parts.Insert(0, (Get-PSCxUnitOwnName -Boundary $outer))
                $seen = $outer
            }
        }
        $p = $p.Parent
    }
    $Index.UnitName[$Boundary] = '{0}@{1}' -f ($parts -join '/'), $Boundary.Extent.StartOffset
    return [string]$Index.UnitName[$Boundary]
}

function Get-PSCxUnitKey {
    # Nearest enclosing unit key, else '<script-body>'.
    [OutputType([string])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Index, [Parameter(Mandatory)] $Node)
    $boundary = Get-PSCxUnitBoundary -Index $Index -Node $Node
    if ($boundary) { return Get-PSCxUnitName -Index $Index -Boundary $boundary }
    return '<script-body>'
}

function Get-PSCxNesting {
    # Count of nesting-raising ancestors up to (not crossing) the enclosing unit.
    [OutputType([int])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Index, [Parameter(Mandatory)] $Node)
    # An indexer, for the reason Get-PSCxUnitBoundary gives.
    if ($null -eq $Index.Nesting[$Node]) { Initialize-PSCxNodePlace -Index $Index -Node $Node }
    return $Index.Nesting[$Node]
}

function Get-PSCxNodeByTypeName {
    # Every node whose runtime type is EXACTLY this, in document order.
    #
    # An ARRAY, always, and comma-wrapped so PowerShell does not unroll it on the way out: without
    # the comma an empty result reaches the caller as $null and a one-node result as a bare node.
    # Every caller here is a foreach, which forgives both -- a pipeline would not, since
    # `$null | ForEach-Object` runs its body once. The bucket is a List, so this is one copy per
    # ask, which is what the unroll already cost.
    #
    # Exact, because the caller said exact. This replaces `GetType().Name -eq $tn`, which is a
    # different question from `-is` the moment a construct gains a subclass -- and one already
    # has. Get-PSCxNodeByKind below is the other question, spelled separately so neither can
    # quietly answer for the other.
    [OutputType([object[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] $Index,
        [Parameter(Mandatory)] [string]$TypeName
    )
    $bucket = $null
    if ($Index.ByTypeName.TryGetValue($TypeName, [ref]$bucket)) { return , @($bucket) }
    # A type the file contains no instance of: an empty array, never $null -- which the comma is
    # what actually guarantees.
    return , [object[]]@()
}

function Get-PSCxNodeByKind {
    # Every node ASSIGNABLE to one of these types -- the `-is` test -- in document order.
    #
    # Assignability is resolved against the types the file actually holds, not against a list
    # written here, so a subclass this module has never heard of is still matched. That is not
    # hypothetical: BaseCtorInvokeMemberExpressionAst derives from InvokeMemberExpressionAst, so
    # `-is` and `GetType().Name -eq` already disagree on `: base()` chaining, and a bucket lookup
    # that ignored the difference would silently drop a construct.
    #
    # Comma-wrapped for the reason Get-PSCxNodeByTypeName gives. There is no shortcut for the
    # single-bucket case: the caller could not tell its answer from this one by content or by
    # order, and a branch nothing can observe is one no test can distinguish from its own absence.
    [OutputType([object[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] $Index,
        [Parameter(Mandatory)] [type[]]$Type
    )
    $merged = [System.Collections.Generic.List[object]]::new()
    foreach ($t in $Index.ByType.Keys) {
        if (Test-PSCxAssignable -Type $Type -Candidate $t) { $merged.AddRange([object[]]$Index.ByType[$t]) }
    }
    # Back into document order. A dictionary enumerates its keys in no defined order, so a union
    # spanning two buckets would otherwise group every node of one type before every node of the
    # other -- reordering the rows -Detailed publishes, which a reader scans by line.
    #
    # By the walk rather than by extent offset: a node and the node it CONTAINS can start at the same
    # offset, and pre-order puts the container first, which an offset comparison has no way to know.
    # Intersect keeps the order of its first list, so it gives the walk's nodes that are in the union.
    return , [object[]][System.Linq.Enumerable]::ToArray(
        [System.Linq.Enumerable]::Intersect([object[]]$Index.Node, $merged))
}

function Test-PSCxAssignable {
    # Whether a candidate type satisfies any of the types asked for.
    [OutputType([bool])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [type[]]$Type,
        [Parameter(Mandatory)] [type]$Candidate
    )
    foreach ($t in $Type) {
        if ($t.IsAssignableFrom($Candidate)) { return $true }
    }
    return $false
}

function Get-PSCxUnitSpan {
    # Every unit except the script body, with the offsets its text starts and ends at: unit key ->
    # [pscustomobject]@{ Start; End; StartLine; EndLine }. The ONE enumeration of units -- Get-PSCxUnitTable
    # is derived from it -- so the units a line count is attributed to and the units that are
    # scored cannot disagree about which units exist.
    [OutputType([hashtable])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Index)
    $spans = @{}
    # From the index's type buckets, not a FindAll of its own: the index already walked the tree
    # and filed every node by type, and a second walk invoking a PowerShell predicate per node
    # was a fifth of a file's measurement (#155). The buckets are by EXACT type name, which is
    # what the predicate it replaced tested.
    foreach ($typeName in $script:PSCxUnitBoundaryTypes) {
        foreach ($node in (Get-PSCxNodeByTypeName -Index $Index -TypeName $typeName)) {
            # An ENUM member is a PropertyMemberAst too, and an initialised one -- `Red = 1` --
            # would otherwise become a unit while a bare `Green` would not, making an enum's
            # complexity depend on whether anyone numbered its members. A label is not code;
            # there is nothing in it to measure. A property with no initialiser has no body.
            if ($node -is [System.Management.Automation.Language.PropertyMemberAst] -and
                (($node.Parent -is [System.Management.Automation.Language.TypeDefinitionAst] -and $node.Parent.IsEnum) -or
                -not $node.InitialValue)) { continue }
            $unit = Resolve-PSCxUnitBoundary -Boundary $node
            $spans[(Get-PSCxUnitName -Index $Index -Boundary $unit)] = [pscustomobject]@{
                Start = $unit.Extent.StartOffset; End = $unit.Extent.EndOffset; StartLine = $unit.Extent.StartLineNumber
                EndLine = $unit.Extent.EndLineNumber
            }
        }
    }
    return $spans
}

function Get-PSCxUnitTable {
    # Baseline unit -> start-line map: every function, every class method and
    # initialised property, plus the script body -- so a decision-free unit still
    # reports (cyclomatic 1 / cognitive 0). A projection of Get-PSCxUnitSpan.
    [OutputType([hashtable])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Index)
    $units = @{ '<script-body>' = 1 }
    $spans = Get-PSCxUnitSpan -Index $Index
    foreach ($k in $spans.Keys) { $units[$k] = $spans[$k].StartLine }
    return $units
}

function Test-PSCxSelfCall {
    # True when a command calls the FUNCTION it sits in, for direct-recursion detection.
    # False when the nearest body-owner is a class member: a bare command inside a method is a
    # command lookup, never a call to the method, so walking past the method to an outer
    # function would attribute recursion to the wrong unit. False at file scope too.
    #
    # Compared as the function each side NAMES, not as written (#158): `MyMod\Get-Fact` and
    # `global:Get-Fact` both call Get-Fact, and so does `Get-Fact` inside `function global:Get-Fact`
    # -- an exact match on the text missed all three. A module qualifier is ONE segment before a
    # backslash; anything reading as a path -- `.\Get-Fact`, `C:\Get-Fact`, `~\x`, two segments --
    # runs a script rather than this function, so it is left as written and never matches.
    #
    # A command with no name can still be the function (#182): `& ${function:Get-Fact}` runs its
    # body, and `& $MyInvocation.MyCommand` (or `.Name`) runs whatever is executing. At file scope
    # the unit is the script, and Test-PSCxScriptSelfCall answers instead.
    [OutputType([bool])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Index, [Parameter(Mandatory)] $Node)
    $boundary = Get-PSCxUnitBoundary -Index $Index -Node $Node
    if ($null -eq $boundary) { return Test-PSCxScriptSelfCall -Node $Node }
    if ($boundary -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) { return $false }
    $own = $boundary.Name -replace $script:PSCxScopeModifierPattern, ''
    $called = $Node.GetCommandName()
    if ($null -ne $called) {
        return ($called -replace $script:PSCxModuleQualifierPattern, '' -replace $script:PSCxScopeModifierPattern, '') -eq $own
    }
    # `$function:Get-Fact` is NOT this: it parses as `$function:Get` followed by the text `-Fact`,
    # and fails at run time. Only the braced form names a hyphenated function, and the variable
    # path carries it whole either way.
    $first = $Node.CommandElements[0]
    if ($first -is [System.Management.Automation.Language.VariableExpressionAst]) {
        return ($first.VariablePath.DriveName -eq 'function') -and
            (($first.VariablePath.UserPath -replace '^function:', '') -eq $own)
    }
    return ($first.Extent.Text -match '^\$MyInvocation\.MyCommand(\.Name)?$') -and (Test-PSCxOwnInvocation -Node $Node)
}

function Test-PSCxScriptSelfCall {
    # True when a command at file scope runs the script it sits in (#182) -- the `<script-body>`
    # unit's recursion. The forms are the idioms, matched as text, and nothing is resolved:
    #
    #   $PSCommandPath                         the running script's path
    #   $MyInvocation.MyCommand[.Path]         the running script, when no script block intervenes
    #   .\Name.ps1, $PSScriptRoot\Name.ps1     the file's OWN name, either separator, quoted or not
    #
    # `.\` is relative to the current location rather than the script's folder, so it is the same
    # file only by convention -- the one every script written to call itself follows. The file name
    # comes from the tree: Parser::ParseFile records it on every extent, and a tree parsed from text
    # has none, so the third form cannot match there.
    [OutputType([bool])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Node)
    $text = $Node.CommandElements[0].Extent.Text -replace '^["'']|["'']$', ''
    if ($text -eq '$PSCommandPath') { return $true }
    if ($text -match '^\$MyInvocation\.MyCommand(\.Path)?$') { return Test-PSCxOwnInvocation -Node $Node }
    $file = $Node.Extent.File
    if (-not $file) { return $false }
    return $text -match ('^(\.|\$PSScriptRoot)[\\/]' + [regex]::Escape([System.IO.Path]::GetFileName($file)) + '$')
}

function Test-PSCxOwnInvocation {
    # True when no script block lies between a command and the body of its unit, so that
    # `$MyInvocation` there is the unit's own. `& { & $MyInvocation.MyCommand }` runs the block,
    # which has an invocation of its own -- measured, not assumed. A block passed to
    # ForEach-Object shares its caller's, but a static walk cannot tell which command a block
    # will be handed to, so every block stops the match: a missed recursion rather than an
    # invented one.
    [OutputType([bool])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Node)
    for ($p = $Node.Parent; $p -isnot [System.Management.Automation.Language.FunctionDefinitionAst]; $p = $p.Parent) {
        if ($null -eq $p) { return $true }
        if ($p -is [System.Management.Automation.Language.ScriptBlockExpressionAst]) { return $false }
    }
    return $true
}

function Get-PSCxEnclosingMethod {
    # Nearest enclosing class method/constructor, else $null. Method recursion goes
    # through a member invocation ($this.X()), not a command, so it needs the AST
    # node -- the class name on it is what tells a static self-call apart.
    [OutputType([System.Management.Automation.Language.Ast])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Index, [Parameter(Mandatory)] $Node)
    $boundary = Get-PSCxUnitBoundary -Index $Index -Node $Node
    if ($boundary -is [System.Management.Automation.Language.FunctionMemberAst]) { return $boundary }
    return $null
}

function Test-PSCxFlowCommand {
    # True when a node is a call to a cmdlet, or an intrinsic method, that acts as control flow.
    #
    # Matched on the name as WRITTEN, because that is all a static walk has: `%` and
    # ForEach-Object are the same command at run time and different text here, so both
    # spellings are listed rather than resolved.
    [OutputType([bool])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Node)
    # The method form is matched by name alone, as the cmdlet is: `.ForEach('Name')` counts as
    # `ForEach-Object Name` does. INSTANCE calls only -- the intrinsics are never static, so
    # `[Type]::Where()` is somebody else's method. A computed name (`$x.$m()`) has no Value,
    # and -contains answers False for it, as it does for a nameless command below.
    if ($Node -is [System.Management.Automation.Language.InvokeMemberExpressionAst]) {
        return (-not $Node.Static) -and ($script:PSCxFlowMethods -contains $Node.Member.Value)
    }
    if ($Node -isnot [System.Management.Automation.Language.CommandAst]) { return $false }
    # No guard for a null name: a command invoked through a variable (`& $cmd`) has none,
    # and -contains already answers False for it. A guard here would be unreachable by any
    # observation, which is how it was found -- both of its mutants survived.
    return $script:PSCxFlowCommands -contains $Node.GetCommandName()
}

function Get-PSCxFlowNode {
    # Every call in the file that acts as control flow, in document order.
    #
    # Found once and remembered, because both metrics score them and a file has far more commands
    # than anything else they ask about.
    [OutputType([object[]])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Index)
    if ($null -eq $Index.FlowNode) {
        $calls = Get-PSCxNodeByKind -Index $Index -Type ([System.Management.Automation.Language.CommandAst], [System.Management.Automation.Language.InvokeMemberExpressionAst])
        $Index.FlowNode = @(foreach ($n in $calls) { if (Test-PSCxFlowCommand -Node $n) { $n } })
    }
    return , $Index.FlowNode
}

function Get-PSCxSelfCallCandidate {
    # The commands Test-PSCxSelfCall has to be asked about: a cheap sieve in front of it, since most
    # commands in a file name neither a function of that file nor a script.
    #
    # It may let through a command that is no self-call, and must never hold one back, so it asks less
    # than the test does: no name at all, a name that starts as a script path does (`.` or `$`), or
    # the name of ANY function in the file, wherever that function is.
    [OutputType([System.Management.Automation.Language.CommandAst])]
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Index)
    # The comparison -eq makes, which is not the one a hashtable literal makes.
    $own = [hashtable]::new([System.StringComparer]::InvariantCultureIgnoreCase)
    foreach ($f in (Get-PSCxNodeByTypeName -Index $Index -TypeName 'FunctionDefinitionAst')) {
        $own[($f.Name -replace $script:PSCxScopeModifierPattern, '')] = $true
    }
    foreach ($n in (Get-PSCxNodeByTypeName -Index $Index -TypeName 'CommandAst')) {
        $name = $n.GetCommandName()
        if ($null -eq $name -or $name -match '^[.$]' -or $own[($name -replace $script:PSCxModuleQualifierPattern, '' -replace $script:PSCxScopeModifierPattern, '')]) { $n }
    }
}
