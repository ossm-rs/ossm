# Prints the wasm-bindgen crate version locked by the bindings. The
# wasm-bindgen CLI must match it exactly, so this is the version to install.
# Fails if the bindings' lockfiles disagree. Mirrors wasm-bindgen-version.sh.
#
# On failure it prints the reason to stdout and exits 1, so callers can show it.

$root = Split-Path -Parent $PSScriptRoot

$locked = foreach ($dir in Get-ChildItem (Join-Path $root "bindings") -Directory) {
    $lock = Join-Path $dir.FullName "Cargo.lock"
    if (-not (Test-Path $lock)) { continue }
    $match = Select-String -Path $lock -Pattern '^name = "wasm-bindgen"$' -Context 0,1 | Select-Object -First 1
    if ($match) {
        [pscustomobject]@{
            Lock    = "bindings/$($dir.Name)/Cargo.lock"
            Version = $match.Context.PostContext[0] -replace '^version = "(.*)"$', '$1'
        }
    }
}
$locked = @($locked)
$versions = @($locked | ForEach-Object { $_.Version } | Sort-Object -Unique)

if ($versions.Count -eq 0) {
    "no Cargo.lock under bindings/ depends on wasm-bindgen"
    exit 1
}
if ($versions.Count -gt 1) {
    "bindings lock different wasm-bindgen versions:"
    foreach ($l in $locked) { "  {0,-40} {1}" -f $l.Lock, $l.Version }
    exit 1
}

$versions[0]
exit 0
