# 0030. AWS CLI credentials per profile, and the SSO caches that stay shared

- Status: Accepted
- Date: 2026-11-29

## Context and problem statement

Referred to in code and changelog as ADR-030. Amends [ADR 0021](0021-per-tab-profiles.md), which lists "AWS … shared
by every profile" as a negative consequence: a hand-typed `aws` in a client's tab used the owner's `~/.aws`, so its
default profile, its keys and its SSO sessions, whatever the tab's profile was.

The AWS CLI v2 reads its two files from variables and has no variable for its caches. What the documentation and the
source say (checked 2026-11-29):

| Item | Override | Source |
|---|---|---|
| `~/.aws/config` | `AWS_CONFIG_FILE` | [Environment variables](https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-envvars.html) |
| `~/.aws/credentials` | `AWS_SHARED_CREDENTIALS_FILE` | Same page |
| Profile to use | `AWS_PROFILE` (environment keys `AWS_ACCESS_KEY_ID`… win over it) | Same page; [precedence](https://docs.aws.amazon.com/cli/latest/userguide/cli-chap-configure.html) |
| `aws login` cache, `~/.aws/login/cache` | `AWS_LOGIN_CACHE_DIRECTORY` | [Login with console credentials](https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-sign-in.html); `get_login_token_cache_directory` in `awscli/botocore/utils.py` |
| SSO token cache, `~/.aws/sso/cache` | **None** | Not in the variables page; `SSO_TOKEN_DIR` is a constant in `awscli/customizations/sso/utils.py` (aws-cli `v2` branch) |
| Role credentials cache, `~/.aws/cli/cache` (assume-role, web identity, SSO role credentials) | **None** | Not in the variables page; `CACHE_DIR` is a constant in `awscli/customizations/assumerole.py` |

How the SSO token cache is keyed: [the SSO page](https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-sso.html)
says the token is cached under `sso/cache` "with a filename based on the session name" for an `sso-session`, and
"based on the `sso_start_url`" for a legacy profile; `SSOTokenLoader._generate_cache_key` hashes the session name when
there is one (SHA-1) and the start URL only otherwise. The cached role credentials are keyed by a hash of the account
id, the role name and the session name (or the start URL): `SSOCredentialFetcher._create_cache_key` in
`botocore/credentials.py`.

So the brief's starting assumption, "tokens are keyed by the start URL, so different organisations never collide", is
only true for legacy profiles. With an `sso-session` (what `aws configure sso` writes by default), two organisations
whose sessions have the same **name** share one cache file: the second login overwrites the first one's token.

## Decision drivers

- A client's tab must not use the owner's AWS keys, default profile or SSO sessions by accident.
- Only documented variables; no wrapper around `aws`, no change to the owner's `~/.aws`.
- Say exactly what stays shared, and give the owner a check that catches the collision that matters.

## Considered options

- **A. The two files per profile, plus the login cache, and an audit of session names (chosen).** Uses the documented
  variables; the SSO caches stay in `~/.aws` and the audit warns when two profiles (or a profile and `~/.aws/config`)
  name the same `sso-session`.
- **B. A different `HOME` for `aws`.** A wrapper that runs `aws` with `HOME=~/.config/ws-agent/NAME` would move every
  cache, but every tool that `aws` starts (`credential_process`, the pager, plugins) would get that HOME too, and
  every other SDK (Terraform, boto3 scripts) would still read `~/.aws`: two behaviours per tab.
- **C. Leave AWS out of profiles** (ADR 0021 as it was). Simplest, and a client's tab keeps the owner's AWS identity.

## Decision

Option **A**.

- A custom profile has `~/.config/ws-agent/NAME/aws/{config,credentials}` (folder 0700, files 0600) and
  `aws/login/cache`, created by `ws-profile new` and, for older profiles, by `ws-profile setup` (which `install.sh`
  runs). `wsp_exports` sets `AWS_CONFIG_FILE`, `AWS_SHARED_CREDENTIALS_FILE`, `AWS_LOGIN_CACHE_DIRECTORY` and, when
  `profile.conf` has `aws_profile=` (`ws-profile new … --aws-profile NAME`), `AWS_PROFILE`; it unsets the owner's
  `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN`, `AWS_DEFAULT_PROFILE` and, without
  `aws_profile`, `AWS_PROFILE`, because keys in the environment win over the files. The variables are in `WSP_VARS`;
  going back to `work` or `personal` drops the paths under `~/.config/ws-agent` and the `AWS_PROFILE` a custom profile
  set. `work` and `personal` keep `~/.aws`, as they keep `~/.azure`.
- `ws-profile login NAME aws` (also in the full sequence, and refused inside Claude) runs `aws configure sso` with the
  profile's environment, or `aws sso login` once its config has an `sso-session`; it suggests the session name
  `ws-NAME`. Without the AWS CLI it says so and the other logins go on.
- `show`, `status` and `list` read the profile's files only (section names, never values) and, for each
  `sso-session`, the `expiresAt` of its file in `~/.aws/sso/cache`: no `aws` call, no network.
- `ws-profile audit` fails when a profile's AWS file is, links to or hard-links `~/.aws`, warns on modes other than
  0700/0600, on a profile without its AWS files, and on two profiles (or a profile and `~/.aws/config`) that name the
  same `sso-session`.
- The guard, in a custom profile's tab, blocks changing those variables and `aws sso login|logout`, `aws configure
  sso|sso-session` and `aws login|logout`. Agent identities (`tmux-level --agent`) keep the owner's AWS setup.
- The sandbox already denies `~/.config/ws-agent` and `~/.aws` as a whole; nothing changes there.

## Consequences

- Positive: an `aws` typed in a client's tab uses that client's config, keys and default profile, never the owner's
  keys or `[default]`; the `aws login` tokens are per profile too.
- Negative: **`~/.aws/sso/cache` and `~/.aws/cli/cache` stay shared by every profile and by `work`**: they have no
  override. Tokens are keyed by the `sso-session` name (legacy profiles: the start URL), so sessions with different
  names, or legacy profiles of different organisations, do not collide; two profiles whose sessions have the same name
  share one SSO token (the second login replaces the first), whatever their start URLs. Name each profile's session
  after it (`ws-NAME`); `ws-profile audit` warns on a repeated name.
- Negative: any process of the owner's user can read those caches; the sandbox denies `~/.aws` to sandboxed
  commands, but a command excluded from the sandbox, or another SDK, reads them as before.
- Negative: other AWS tools follow the same variables only when they honour them (the AWS SDKs do; check each tool);
  a tool with its own path setting (Terraform's `shared_credentials_files`, for example) is not covered.
- Negative: going back to `work` in the same shell unsets an `AWS_PROFILE` of your own that a custom profile had
  replaced; a new shell gets it back from your startup files.
