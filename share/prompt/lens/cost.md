### Check: wasted money (`kind: "cost"`)

Look at what the diff makes the project pay for: compute, database reads and writes, bandwidth, storage, paid API and model calls, CI minutes, logs and analytics events. Report work that costs more than the job needs:

- the same query, call or calculation repeated in a loop, on every render, event or tick, when once or a batch would do;
- a read, scan or subscription that grows with all the data or wakes far more often than its result changes;
- a timer, retry or poll that runs more often than needed, or without a limit;
- a bigger model, machine or payload than the job needs;
- a log line or event nobody needs, above all one written per item, request or tick, or one carrying a whole object.

Name what triggers it, how often it runs or what it grows with, and the cheaper version. Never guess a price. Leave alone work that runs rarely on little data, and a log of an error, a payment or a security event.
