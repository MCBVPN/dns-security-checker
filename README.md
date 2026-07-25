# DNS Email Security Checker

A Python CLI tool that checks a domain's SPF, DMARC, and DNSSEC
configuration — the three core protections against email spoofing,
phishing, and DNS tampering.

## Why this matters

Missing or misconfigured SPF/DMARC records are one of the most common
reasons domains get impersonated in phishing campaigns. This tool
gives a fast, clear read on whether a domain is protected — and how
strong that protection actually is (not just whether a record exists).

## Features

- Detects SPF records and evaluates policy strength (`-all` vs `~all`
  vs `?all`)
- Detects DMARC records and evaluates policy (`reject` / `quarantine`
  / `none`)
- Checks whether DNSSEC is enabled
- Flags common misconfigurations (e.g. multiple SPF records, which is
  invalid per RFC 7208)
- Human-readable terminal output, with optional JSON export

## Usage

```bash
pip install -r requirements.txt
python3 checker.py example.com
```

Export results as JSON:

```bash
python3 checker.py example.com --json report.json
```

## Example output

```
=== DNS Email Security Report: example.com ===

-- SPF --
  Record: v=spf1 include:_spf.example.com -all
  Policy: hard fail (-all) (strength: strong)

-- DMARC --
  Record: v=DMARC1; p=quarantine; rua=mailto:dmarc@example.com
  Policy: p=quarantine (strength: medium)

-- DNSSEC --
  Enabled
```

## Tech stack

- Python 3
- `dnspython` for DNS resolution and DNSSEC checks

## Roadmap

- [ ] Add MX record and mail server TLS check
- [ ] Add BIMI record detection
- [ ] Support scanning multiple domains from a file

## License

MIT
