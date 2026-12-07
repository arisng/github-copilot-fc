<#
.SYNOPSIS
    Refuse to commit under a fixture git identity.
.DESCRIPTION
    A test fixture identity leaking into the real clone's `.git/config` stamps
    every subsequent commit with an author that does not exist. Retro
    2026-12-06: the clone carried `alice <alice@example.com>`, and it had
    already produced commits on `origin/main` before anyone noticed; the
    repair was a full history rewrite plus a force-push.

    Only the unambiguous case fails: an author EMAIL on a reserved
    documentation/test domain (RFC 2606 `example.com|.test|.invalid`) or the
    bare `t@t` fixture spelling. A real person's name is never judged — an
    "alice" or "Test User" display name can be legitimate, so only the domain
    is inspected, which no real contributor uses.

    Unset identity PASSES: git itself refuses to commit without one, so no
    bad author can be recorded. CI runners set identity from the environment,
    so a missing local config is normal there.

    Checks the LOCAL config only. A global or system identity is the user's
    own business and is not this repo's guardrail.
.PARAMETER RepoRoot
    Repository to inspect. Defaults to the current directory.
.EXAMPLE
    pwsh -NoProfile -File scripts/workspace/check-author-identity.ps1
#>
[CmdletBinding()]
param(
    [string]$RepoRoot = (Get-Location).Path
)

$ErrorActionPreference = 'Stop'

$top = (& git -C $RepoRoot rev-parse --show-toplevel 2>$null)
if (-not $top) {
    Write-Output '[PASS] author: not a git work tree (identity gate inert)'
    exit 0
}

$email = (& git -C $RepoRoot config --local --get user.email 2>$null)
if (-not $email) {
    Write-Output '[PASS] author: no local user.email (git refuses to commit without one)'
    exit 0
}
$email = "$email".Trim()

$fixtureDomain = '^[^@]+@(example\.(com|org|net|test|invalid)|test\.local)$'
if ($email -match $fixtureDomain -or $email -match '^t@t$') {
    $name = (& git -C $RepoRoot config --local --get user.name 2>$null)
    $label = if ($name) { "$name <$email>" } else { $email }
    Write-Output "[FAIL] author: local git identity is a fixture ($label). Every commit it stamps carries an author that does not exist, and fixing it later means a history rewrite. Set the real identity: git config --local user.name '<Your Name>'; git config --local user.email '<you@your-domain>'"
    exit 1
}

$name = (& git -C $RepoRoot config --local --get user.name 2>$null)
$shown = if ($name) { "$name <$email>" } else { $email }
Write-Output "[PASS] author: local identity is $shown"
exit 0
