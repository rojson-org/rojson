# Security

## Supported versions

Only the latest series, currently 0.5.

## Reporting a vulnerability

Send it through the [private form](https://github.com/rojson-org/rojson/security/advisories/new) or to security@rojson.org. Please do not open a public issue before the fix.

Include the language, the library version and a file that reproduces the problem.

## What counts as a vulnerability

- A file that hangs or terminates the program, or causes invalid memory access.
- Memory or time far beyond what the limits in the "Limits" section of `spec/SPEC.md` allow.
- Libraries that disagree on whether to accept a file, or that return different values for it.
- Content that changes classes, prototypes or files beyond what the caller asked for.

CRC-32 does not protect against tampering, and the content is not encrypted. This is expected and stated in the specification.
