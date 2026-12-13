# Public visibility review

The audit covered the default branch at `560fd67` and the 15 pull request heads advertised by GitHub before publication.
Changing visibility also exposes [retained Actions history and logs](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/managing-repository-settings/setting-repository-visibility#changing-from-private-to-public).

## Evidence

| Surface                  | Coverage                                                                                                                                                               | Result                                                                                                                                                                                                       |
| ------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Git history              | One branch, 15 pull request heads, and 136 distinct reachable commits                                                                                                  | Gitleaks 8.30.1 reported no findings beyond the reviewed exceptions.                                                                                                                                         |
| Pull requests and issues | 15 pull requests, 39 issue API records including pull requests, 33 conversation comments, two inline review comments, and review bodies queried for every pull request | Gitleaks reported no findings and the text contained no matches for the historical author and committer addresses or the known local account path.                                                           |
| Actions history          | 102 run attempts, of which 62 returned logs and 40 returned HTTP 410                                                                                                   | The 62 archives contained 239 log files. Gitleaks reported no findings, and targeted checks found no historical author or committer addresses, known local account paths, or literal Apple team assignments. |
| Artifacts and releases   | Repository Actions artifacts and releases API listings                                                                                                                 | Zero artifacts and zero releases.                                                                                                                                                                            |

The no-exceptions Git scan reported 20 matches.
Eighteen were APNs example or test values matched by the generic API key rule, and two were occurrences of an intentionally malformed PEM test fixture.
The existing exclusions identify each occurrence by fingerprint.

## Exposure decision

No credential finding requires rotation or a history rewrite based on the scanned material.
The default branch had 129 reachable commits, with 128 author emails and 129 committer emails outside GitHub's noreply domain.
The owner approved retaining history with these identifiers, including the historical local path and Apple settings, after reviewing the audit gaps.
On 2026-12-14 the repository became public.
An unauthenticated GitHub API request confirmed public visibility.
Use a GitHub noreply address for future commits when author privacy is desired.
If remediation for another finding makes a future rewrite necessary, anonymize author and committer email addresses in the same rewrite.

Historical iOS project settings identify an Apple development team and iCloud containers.
These identifiers are distinct from signing keys and credentials.
[The configuration follow-up](https://github.com/AndrewDongminYoo/quota_connector/issues/18) covers replacing the current defaults with local overrides.
A historical plan also contains a literal local account path.
The current plan uses a portable home directory reference.

The audit covers advertised refs and current GitHub text returned by the API, rather than historical edits, deleted content, or GitHub-internal refs.
The 40 unavailable log archives could not be inspected.
Pattern matching can miss information that does not resemble a known credential.
Third-party licensing and brand permissions are covered separately in the [third-party notices](../../THIRD_PARTY_NOTICES.md).
