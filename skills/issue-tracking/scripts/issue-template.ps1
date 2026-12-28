<#
.SYNOPSIS
    Lists, prints, or validates the issue templates (issue-tracking skill).

.DESCRIPTION
    Template-driven filing for both stores (references/issue-templates.md).

    local-markdown: the effective template set is the skill default for every
    issue type (assets/issue-templates, GitHub-conventional markdown templates)
    replaced per type by consumer overrides registered in
    .issues/issue-tracker.json (issueTemplatesDir + issueTemplateOverrides).

    github: the repo's GitHub Issue Forms (.github/ISSUE_TEMPLATE/*.yml) are the
    templates. Each form declares a title prefix and required fields, which
    become the required `## <label>` body sections (GitHub validates forms in
    the web UI only; `gh issue create` and the API bypass them).

    Modes (pass exactly one):
      -List         local: one registry row per type:
                      TEMPLATE|<type>|<source>|<path>|<name>
                    github: one row per Issue Form:
                      FORM|<stem>|<title-prefix>|<required sections '; '-joined>
      -Show <key>   print the filing skeleton: local = the store-file frontmatter
                    block plus the template body; github = the form's title
                    prefix plus its required `## <label>` sections in form order
                    (exit 1 when the template/form is missing or invalid)
      -Validate     validate the whole effective set and the registration
                    (TEMPLATE/FORM errors, exit 1) - the standalone template gate
      -Check        github only: verify a draft filing against the forms -
                    -Title <draft title> [-Body <text> | -BodyFile <path>]
                    [-Form <stem>] - the title prefix, the required sections
                    and the written acceptance-criteria checklist item (FORM
                    errors, exit 1)

    Tracker guard: azure-devops is refused (issue-tracking skill, step 0); a
    missing manifest behaves as local-markdown.

    Run from the repo root (the store and manifest resolve from the current
    directory). The script ships inside the issue-tracking skill folder next
    to its SKILL.md: pwsh ~/.agents/skills/issue-tracking/scripts/issue-template.ps1

.EXAMPLE
    pwsh ~/.agents/skills/issue-tracking/scripts/issue-template.ps1 -List
.EXAMPLE
    pwsh ~/.agents/skills/issue-tracking/scripts/issue-template.ps1 -Show bug
.EXAMPLE
    pwsh ~/.agents/skills/issue-tracking/scripts/issue-template.ps1 -Validate
#>
param(
    [switch]$List,
    [string]$Show,
    [switch]$Validate,
    [switch]$Check,
    [string]$Form,
    [string]$Title,
    [string]$Body,
    [string]$BodyFile
)

$ErrorActionPreference = 'Stop'
. (Join-Path -Path $PSScriptRoot -ChildPath 'issue-template-lib.ps1')
. (Join-Path -Path $PSScriptRoot -ChildPath 'issue-forms-lib.ps1')

$modeCount = @($List, $Validate, $Check).Where({ $_ }).Count
if ($PSBoundParameters.ContainsKey('Show') -and -not [string]::IsNullOrWhiteSpace($Show)) { $modeCount++ }
if ($modeCount -ne 1) {
    "issue-template: pass exactly one of -List, -Show <key>, -Validate, -Check"
    exit 1
}

# --- Manifest: tracker guard + registry (references/manifest-schema.md) ------
$manifestPath = Join-Path -Path '.issues' -ChildPath 'issue-tracker.json'
if (-not (Test-Path -LiteralPath $manifestPath) -and (Test-Path -LiteralPath (Join-Path -Path '.github' -ChildPath 'issue-tracker.json'))) {
    "issue-template: legacy manifest at .github/issue-tracker.json - migrate it first: New-Item -ItemType Directory -Force .issues; git mv .github/issue-tracker.json .issues/issue-tracker.json (issue-tracking skill, references/migration.md)"
    exit 1
}
$tracker = 'local-markdown'
$manifest = $null
$names = @()
if (Test-Path -LiteralPath $manifestPath) {
    $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $names = @($manifest.PSObject.Properties.Name)
    if ($names -contains 'tracker' -and
        -not [string]::IsNullOrWhiteSpace([string]$manifest.tracker)) {
        $tracker = [string]$manifest.tracker
    }
}

# --- GitHub Issue Forms mode (tracker: github) -------------------------------
if ($tracker -eq 'github') {
    $forms = Get-GithubIssueForms -Dir $script:GithubIssueFormsDir
    $formsLabel = $forms.Dir -replace '\\', '/'

    if ($Validate) {
        if ($forms.Errors.Count -gt 0) {
            foreach ($err in $forms.Errors) { "FORM   $err" }
            "issue-template: FAILED - fix the FORM errors above, then re-run"
            exit 1
        }
        if (-not $forms.Exists -or @($forms.Forms).Count -eq 0) {
            "issue-template: OK (no GitHub Issue Forms under $formsLabel)"
            exit 0
        }
        "issue-template: OK ($(@($forms.Forms).Count) GitHub Issue Forms)"
        exit 0
    }

    if ($List) {
        foreach ($formItem in @($forms.Forms)) {
            $prefix = if ([string]::IsNullOrWhiteSpace($formItem.TitlePrefix)) { '-' } else { $formItem.TitlePrefix }
            $sections = @($formItem.RequiredSections) -join '; '
            "FORM|$($formItem.Stem)|$prefix|$sections"
        }
        if ($forms.Errors.Count -gt 0) {
            foreach ($err in $forms.Errors) { "FORM   $err" }
            "issue-template: FAILED - fix the FORM errors above, then re-run"
            exit 1
        }
        exit 0
    }

    if ($Check) {
        if ([string]::IsNullOrWhiteSpace($Title)) {
            "issue-template: -Check needs -Title <draft title>"
            exit 1
        }
        $draftBody = $null
        if (-not [string]::IsNullOrWhiteSpace($BodyFile)) {
            if (-not (Test-Path -LiteralPath $BodyFile)) {
                "issue-template: -BodyFile '$BodyFile' not found"
                exit 1
            }
            $draftBody = [System.IO.File]::ReadAllText((Resolve-Path -LiteralPath $BodyFile).Path)
        }
        elseif ($PSBoundParameters.ContainsKey('Body')) {
            $draftBody = $Body
        }
        $result = Get-GithubIssueFormViolations -Set $forms -Title $Title -Body $draftBody -Form $Form
        if ($result.Violations.Count -gt 0) {
            foreach ($v in $result.Violations) { "FORM   $v" }
            "issue-template: FAILED - the draft does not satisfy the GitHub Issue Forms above"
            exit 1
        }
        $matched = if ($null -ne $result.Form) { $result.Form.Stem } else { 'none' }
        "issue-template: OK (issue form '$matched' satisfied)"
        exit 0
    }

    if ($PSBoundParameters.ContainsKey('Show') -and -not [string]::IsNullOrWhiteSpace($Show)) {
        $shownForm = Get-GithubIssueFormByKey -Set $forms -Key $Show
        if ($null -eq $shownForm) {
            $stems = (@($forms.Forms) | ForEach-Object { $_.Stem }) -join ', '
            if ($stems) { "issue-template: unknown issue form '$Show' (forms: $stems)" }
            else { "issue-template: no GitHub Issue Forms under $formsLabel" }
            exit 1
        }
        "issue-template: filing skeleton for GitHub Issue Form '$($shownForm.Stem)' (tracker github)"
        "# Source: $($shownForm.File)"
        "# File with: gh issue create --title `"<title>`" --parent <number> --milestone `"<active milestone>`" --body-file <path>"
        $titleLine = if ([string]::IsNullOrWhiteSpace($shownForm.Title)) { '<title>' } else { $shownForm.Title }
        "title: $titleLine"
        ""
        foreach ($field in @($shownForm.RequiredFields)) {
            "## $($field.Label)"
            ""
            if ($field.Type -eq 'dropdown' -and @($field.Options).Count -gt 0) {
                "<one of: $(@($field.Options) -join ' | ')>"
            }
            elseif ($field.Label -match $script:GithubIssueAcLabelPattern) {
                "- [ ] <observable outcome>"
            }
            else {
                "<$($field.Label)>"
            }
            ""
        }
        exit 0
    }
}

if ($tracker -ne 'local-markdown') {
    "issue-template: tracker '$tracker' is not supported - templates resolve for tracker local-markdown (markdown store files) and github (GitHub Issue Forms) (issue-tracking skill, step 0)"
    exit 1
}
if ($Check) {
    "issue-template: -Check verifies a GitHub Issue Forms draft (tracker: github); the local-markdown store is checked by issue-tree.ps1 -Check"
    exit 1
}

$templatesDir = '.github/ISSUE_TEMPLATE'
$templatesLabel = '.github/ISSUE_TEMPLATE'
$overrides = $null
$issueTypesOverride = $null
if ($null -ne $manifest) {
    if ($names -contains 'issueTemplatesDir' -and
        -not [string]::IsNullOrWhiteSpace([string]$manifest.issueTemplatesDir)) {
        $templatesDir = [string]$manifest.issueTemplatesDir
        $templatesLabel = $templatesDir -replace '\\', '/'
        if (-not (Test-IssueRepoRelativePath -Value $templatesDir)) {
            "TEMPLATE   ${templatesLabel}: issueTemplatesDir must be repo-relative (no root, no ..)"
            "issue-template: FAILED - fix the TEMPLATE errors above, then re-run"
            exit 1
        }
    }
    if ($names -contains 'issueTemplateOverrides') {
        $overrides = $manifest.issueTemplateOverrides
    }
    if ($names -contains 'issueTypes') {
        $issueTypesOverride = $manifest.issueTypes
    }
}

# Taxonomy first: every later step validates against the configured types.
$taxonomy = Get-IssueTypeTaxonomy -Overrides $issueTypesOverride
if ($taxonomy.Errors.Count -gt 0) {
    foreach ($err in $taxonomy.Errors) { "TEMPLATE   $err" }
    "issue-template: FAILED - fix the TEMPLATE errors above, then re-run"
    exit 1
}
$validTypes = @($taxonomy.Types)
$templateTypes = @($taxonomy.Types)

$defaultsDir = Join-Path -Path $PSScriptRoot -ChildPath '..\assets\issue-templates'
$set = Get-IssueTemplateSet -DefaultsDir $defaultsDir -TemplatesDir $templatesDir `
    -TemplatesLabel $templatesLabel -Overrides $overrides -ValidTypes $templateTypes

# --- -Validate: the whole effective set + registration -----------------------
if ($Validate) {
    if ($set.Errors.Count -gt 0) {
        foreach ($err in $set.Errors) { "TEMPLATE   $err" }
        "issue-template: FAILED - fix the TEMPLATE errors above, then re-run"
        exit 1
    }
    $overrideCount = 0
    if ($null -ne $overrides) { $overrideCount = @($overrides.PSObject.Properties).Count }
    "issue-template: OK ($($set.Templates.Count) templates, $overrideCount override(s))"
    exit 0
}

# --- -List: the resolved registry -------------------------------------------
if ($List) {
    foreach ($typeName in $templateTypes) {
        $template = $set.Templates[$typeName]
        if ($null -eq $template) { continue }
        $source = 'default'
        $defaultPath = Get-IssueTemplateDefaultPath -DefaultsDir $defaultsDir -Type $typeName
        $path = 'skill assets/issue-templates/'
        if ($issueExtensionTypes -contains $typeName) { $path += 'extensions/' }
        $path += "$typeName.md"
        if ($null -ne $overrides -and $null -ne $overrides.PSObject.Properties[$typeName]) {
            $source = 'override'
            $path = "$templatesLabel/$($overrides.PSObject.Properties[$typeName].Value)"
        }
        "TEMPLATE|$typeName|$source|$path|$($template.Name)"
    }
    if ($set.Errors.Count -gt 0) {
        foreach ($err in $set.Errors) { "TEMPLATE   $err" }
        "issue-template: FAILED - fix the TEMPLATE errors above, then re-run"
        exit 1
    }
    exit 0
}

# --- -Show <type>: the filing skeleton ---------------------------------------
$showType = ''
if (-not [string]::IsNullOrWhiteSpace($Show)) { $showType = $Show.Trim().ToLowerInvariant() }
if ($templateTypes -notcontains $showType) {
    "issue-template: unknown issue type '$Show' (configured types: $($templateTypes -join ', '))"
    "issue-template: add it to the manifest's issueTypes list, or register a template for the type you meant"
    exit 1
}
if (-not $set.Templates.ContainsKey($showType)) {
    foreach ($err in $set.Errors) { "TEMPLATE   $err" }
    "issue-template: no usable template for type '$showType' - fix the TEMPLATE errors above"
    exit 1
}
# Filing skeleton: the local store file needs the store frontmatter
# (id/title/status/...), which the GitHub-form template does not carry -
# copying -Show output verbatim would produce an issue file without the
# required `id:` field that the repo's issue lint rejects. The store's
# enums and extra rules live in the repo's .issues/README.md.
"issue-template: filing skeleton for type '$showType' (tracker local-markdown)"
"# Copy into the issue store as NNNN-slug.md - allocate NNNN first:"
"#   pwsh ~/.agents/skills/issue-tracking/scripts/issue-new-id.ps1"
"# Frontmatter enums/rules: the repo's .issues/README.md when it ships one."
"---"
"id: NNNN"
"title: <short title>"
"status: todo"
"priority: P2"
"type: $showType"
"created: <YYYY-MM-DD>"
"theme: NNNN        # owning theme (or parent: NNNN whose chain ends at a theme)"
"# optional shared-contract fields (references/issue-field-contract.md):"
"#   milestone: <milestone title>"
"#   development: <pr-url | owner/repo#N>       (comma list accepted)"
"#   relationships: <relates-to|blocked-by|duplicates>:NNNN"
"---"
""
"# Template below supplies the required body sections; its own frontmatter"
"# (name/about/labels) is GitHub-form metadata - do not copy it into the store file."
""
Get-Content -LiteralPath $set.Templates[$showType].Path -Encoding UTF8 | ForEach-Object { $_ }
exit 0
