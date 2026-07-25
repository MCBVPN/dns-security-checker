#!/usr/bin/env python3
"""
DNS Email Security Checker
----------------------------
Checks a domain for SPF, DMARC, and DNSSEC configuration — the core
protections against email spoofing and phishing.

Usage:
    python3 checker.py example.com
    python3 checker.py example.com --json report.json
"""

import argparse
import json
import sys

import dns.resolver
import dns.dnssec
import dns.name


def get_txt_records(domain: str) -> list:
    try:
        answers = dns.resolver.resolve(domain, "TXT", lifetime=10)
        return [b"".join(r.strings).decode("utf-8", errors="ignore") for r in answers]
    except Exception:
        return []


def check_spf(domain: str) -> dict:
    records = get_txt_records(domain)
    spf_records = [r for r in records if r.startswith("v=spf1")]

    result = {"found": bool(spf_records), "record": spf_records[0] if spf_records else None}

    if spf_records:
        record = spf_records[0]
        if record.strip().endswith("~all"):
            result["policy"] = "soft fail (~all)"
            result["strength"] = "medium"
        elif record.strip().endswith("-all"):
            result["policy"] = "hard fail (-all)"
            result["strength"] = "strong"
        elif record.strip().endswith("?all"):
            result["policy"] = "neutral (?all) — weak, allows spoofing"
            result["strength"] = "weak"
        else:
            result["policy"] = "no explicit 'all' mechanism found"
            result["strength"] = "unknown"

    if len(spf_records) > 1:
        result["warning"] = "Multiple SPF records found — this is invalid per RFC 7208 and can break email delivery"

    return result


def check_dmarc(domain: str) -> dict:
    dmarc_domain = f"_dmarc.{domain}"
    records = get_txt_records(dmarc_domain)
    dmarc_records = [r for r in records if r.startswith("v=DMARC1")]

    result = {"found": bool(dmarc_records), "record": dmarc_records[0] if dmarc_records else None}

    if dmarc_records:
        record = dmarc_records[0]
        if "p=reject" in record:
            result["policy"] = "reject"
            result["strength"] = "strong"
        elif "p=quarantine" in record:
            result["policy"] = "quarantine"
            result["strength"] = "medium"
        elif "p=none" in record:
            result["policy"] = "none"
            result["strength"] = "weak — monitoring only, does not block spoofed mail"
        else:
            result["policy"] = "unknown"
            result["strength"] = "unknown"

    return result


def check_dnssec(domain: str) -> dict:
    result = {"enabled": False}
    try:
        answer = dns.resolver.resolve(domain, "DNSKEY", lifetime=10)
        result["enabled"] = len(answer) > 0
        result["key_count"] = len(answer)
    except dns.resolver.NoAnswer:
        result["enabled"] = False
    except Exception as e:
        result["error"] = str(e)
    return result


def print_report(domain: str, spf: dict, dmarc: dict, dnssec: dict):
    print(f"\n=== DNS Email Security Report: {domain} ===\n")

    print("-- SPF --")
    if spf["found"]:
        print(f"  Record: {spf['record']}")
        print(f"  Policy: {spf.get('policy')} (strength: {spf.get('strength')})")
        if spf.get("warning"):
            print(f"  WARNING: {spf['warning']}")
    else:
        print("  Not found — domain is vulnerable to email spoofing")

    print("\n-- DMARC --")
    if dmarc["found"]:
        print(f"  Record: {dmarc['record']}")
        print(f"  Policy: p={dmarc.get('policy')} (strength: {dmarc.get('strength')})")
    else:
        print("  Not found — no instructions for handling spoofed mail")

    print("\n-- DNSSEC --")
    if dnssec.get("error"):
        print(f"  Could not determine: {dnssec['error']}")
    else:
        status = "Enabled" if dnssec["enabled"] else "Not enabled — DNS responses are not cryptographically signed"
        print(f"  {status}")

    print()


def main():
    parser = argparse.ArgumentParser(description="DNS Email Security Checker (SPF/DMARC/DNSSEC)")
    parser.add_argument("domain", help="Domain to check, e.g. example.com")
    parser.add_argument("--json", help="Optional path to write JSON report", default=None)
    args = parser.parse_args()

    domain = args.domain.replace("https://", "").replace("http://", "").strip("/")

    spf = check_spf(domain)
    dmarc = check_dmarc(domain)
    dnssec = check_dnssec(domain)

    print_report(domain, spf, dmarc, dnssec)

    if args.json:
        report = {"domain": domain, "spf": spf, "dmarc": dmarc, "dnssec": dnssec}
        with open(args.json, "w") as f:
            json.dump(report, f, indent=2)
        print(f"JSON report written to {args.json}")


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        sys.exit(1)
