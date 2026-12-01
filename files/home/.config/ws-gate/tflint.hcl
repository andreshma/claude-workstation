# ~/.config/ws-gate/tflint.hcl — the only tflint configuration the git gate's pre-push uses (A4), instead of the
# repository's .tflint.hcl, whose plugin blocks would run binaries the repository chooses. Only the ruleset bundled
# in tflint; the gate runs it jailed (ws-mcp-jail: the repository read-only, no network, an empty HOME, so no
# plugin directory either).
config {
  call_module_type = "local"
}

plugin "terraform" {
  enabled = true
  preset  = "recommended"
}
