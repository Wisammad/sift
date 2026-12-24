## This PR grew during review

It added {{first}} lines of code when it was first reviewed and adds {{now}} now (tests, docs, lock and generated files not counted). That usually means review findings were answered with more code instead of less.

A reviewer returns one extra finding titled `PR grew during review`, `kind: "reuse"`, `P0`, unless a finding with that title is already posted, whatever its state. Go through everything the PR adds and list in its `body` (up to 150 words here) each piece that can go while the PR still does its job, as `path:line-line`, with the lines it saves and what is given up: handling for a rare case that could be a stated limit, an option or fallback nobody asked for, a helper with one caller, a second check of the same thing. Anchor it on the largest piece. Never list a guard on money, security, privacy or outside data, or code that brings the PR's own fix to another place with the same problem. When nothing can go, leave the finding out.

A verifier confirms it, as `P0`, when the pieces it names can go as described and are worth cutting, and refutes it when they cannot.
