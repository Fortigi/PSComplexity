@{
    RootModule           = 'PSComplexity.psm1'
    ModuleVersion        = '0.8.5'
    GUID                 = '961aa886-4f8e-40c0-9d25-68fd4c52e69f'
    Author               = 'Fortigi'
    CompanyName          = 'Fortigi'
    Copyright            = '(c) Fortigi. MIT licensed.'
    Description          = 'Cyclomatic and cognitive complexity for PowerShell. Cognitive complexity implements the SonarSource metric in full (nesting-aware -- the better signal for "hard to understand"), scoring every reference example exactly as published, and extends it for PowerShell constructs the specification does not cover: ForEach-Object and Where-Object, the .ForEach() and .Where() methods, the && and || pipeline chains, and ?? and ??=. Measures per unit (function/filter, class method/constructor, initialised class property, + script body) via the PowerShell AST; ships a Test-PSComplexity gate for CI.'
    PowerShellVersion    = '7.0'
    CompatiblePSEditions = @('Core')

    FunctionsToExport    = @('Measure-PSComplexity', 'Test-PSComplexity')
    CmdletsToExport      = @()
    VariablesToExport    = @()
    AliasesToExport      = @()

    PrivateData = @{
        PSData = @{
            Tags         = @('complexity', 'cyclomatic', 'cognitive', 'code-quality', 'ast', 'metrics', 'maintainability', 'lint', 'ci')
            LicenseUri   = 'https://github.com/Fortigi/PSComplexity/blob/main/LICENSE'
            ProjectUri   = 'https://github.com/Fortigi/PSComplexity'
            ReleaseNotes = 'PSComplexity 0.8.5

- The metric version is now 4, so a committed baseline has to be written again.
- ForEach-Object and Where-Object also score with their module name in front.
- A report in a new folder is written where you are, also after Set-Location.
- A report no longer fails on the text of an acceptance.
- File names with a space, # or % are written correctly in SARIF.
- The Markdown summary shows <script-body>.
- Two files whose names differ only in case are counted as two.
- Measure-PSComplexity writes its report before it reports an error.
- -CompareTo refuses a report with another schemaVersion.
- -UpdateBaseline no longer writes a baseline that the gate then refuses.

Full release notes: https://github.com/Fortigi/PSComplexity/releases/tag/v0.8.5'
        }
    }
}
