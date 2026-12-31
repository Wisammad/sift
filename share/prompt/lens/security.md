### Check: security (`kind: "security"`)

List what the change lets an outsider control: request bodies, URLs, headers, cookies, file names, third-party and webhook data, text another user stored, a model's answer. Follow each one to every place that uses it, through the existing code too, and ask what a hostile value does there. Report:

- outside data reaching something that interprets it (a query, a page, a script, a shell command, a path, a pattern, a template, an address the server opens) without the check or escaping that exact place needs;
- a door, or one step behind it, where the server does not check who is asking and whether this record is theirs;
- a secret, token or private field that reaches a client, a log, a link or an error, or that can be guessed, reused or never expires;
- a check that can be passed around: another spelling, a partial match, a missing value, a second route, a repeated or simultaneous request;
- a protection the diff removes, weakens or switches off.

Name who attacks, what they send and what they get. If you cannot name all three, do not report it: general hardening advice, and a value only the deployment's own configuration sets, are not findings. A confirmed hole is `P0`.
