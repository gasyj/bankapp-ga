#!/usr/bin/env python3
"""BANKAPPGA-46: post-deployment smoke tests for BankApp.

Runs on each Docker host straight after a deploy, against http://localhost:8080.
Checks health and the critical banking paths with a SYNTHETIC customer and two
accounts it creates itself. Money only moves between those two accounts, and they
are emptied and closed at the end, so no real customer funds are ever touched.

Exit code 0 = every check passed, 1 = something failed (the deploy then rolls back).
Writes JUnit XML so Jenkins can show the results.

Standard library only: the hosts have Python 3 but no extra packages.
"""
import argparse
import json
import time
import urllib.error
import urllib.request
from decimal import Decimal
from xml.sax.saxutils import escape


class Failed(Exception):
    pass


def call(base, method, path, body=None):
    """Send a request; return (status code, parsed JSON or None)."""
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(base + path, data=data, method=method,
                                 headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            raw = r.read()
            return r.status, (json.loads(raw) if raw else None)
    except urllib.error.HTTPError as e:  # 4xx/5xx still has a body worth showing
        raw = e.read()
        try:
            return e.code, json.loads(raw)
        except ValueError:
            return e.code, None


def expect(cond, msg):
    if not cond:
        raise Failed(msg)


def money(x):
    return Decimal(str(x)).quantize(Decimal("0.01"))


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--base-url", default="http://localhost:8080")
    p.add_argument("--env", required=True)
    p.add_argument("--junit", required=True, help="where to write the JUnit XML")
    a = p.parse_args()
    base = a.base_url
    run = time.strftime("%Y%m%d%H%M%S", time.gmtime())
    state = {}
    results = []  # (name, status, seconds, message)

    def step(name, fn):
        # If an earlier step failed, later steps depend on it: report them as skipped.
        if any(r[1] == "failed" for r in results):
            results.append((name, "skipped", 0.0, "skipped because an earlier check failed"))
            print(f"SKIP  {name}")
            return
        t = time.time()
        try:
            fn()
            results.append((name, "passed", time.time() - t, ""))
            print(f"PASS  {name}")
        except Exception as e:  # includes Failed and connection errors
            results.append((name, "failed", time.time() - t, str(e)))
            print(f"FAIL  {name}: {e}")

    def health():
        s, b = call(base, "GET", "/actuator/health")
        expect(s == 200 and b and b.get("status") == "UP", f"health returned {s} {b and b.get('status')}")
        # Only check the db part if health details are shown. Story 62 hides them in prod;
        # the database is proven anyway by the next steps, which write to it.
        db = (b.get("components") or {}).get("db")
        if db is not None:
            expect(db.get("status") == "UP", f"db component is {db.get('status')}")

    def create_customer():
        s, b = call(base, "POST", "/api/v1/customers", {
            "firstName": "Smoke", "lastName": f"Test {run}",
            "email": f"smoke-{a.env}-{run}@smoke.invalid"})  # .invalid can never be a real address
        expect(s == 201, f"create customer returned {s}: {b}")
        state["customer"] = b["id"]

    def open_accounts():
        for key, opening in (("a", "100.00"), ("b", "0.00")):
            s, b = call(base, "POST", "/api/v1/accounts", {
                "customerId": state["customer"], "type": "CHECKING", "openingBalance": opening})
            expect(s == 201, f"open account {key} returned {s}: {b}")
            expect(money(b["balance"]) == money(opening), f"account {key} opened with {b['balance']}")
            state[key] = b["accountNumber"]

    def balance(key):
        s, b = call(base, "GET", f"/api/v1/accounts/{state[key]}")
        expect(s == 200, f"get account {key} returned {s}")
        return money(b["balance"])

    def deposit():
        s, b = call(base, "POST", f"/api/v1/accounts/{state['a']}/deposits",
                    {"amount": "25.00", "description": "SMOKE TEST deposit"})
        expect(s == 200, f"deposit returned {s}: {b}")
        expect(balance("a") == money("125.00"), f"A should be 125.00, is {balance('a')}")

    def transfer():
        s, b = call(base, "POST", "/api/v1/transfers", {
            "fromAccountNumber": state["a"], "toAccountNumber": state["b"],
            "amount": "50.00", "description": "SMOKE TEST transfer"})
        expect(s == 200, f"transfer returned {s}: {b}")
        expect(balance("a") == money("75.00"), f"A should be 75.00, is {balance('a')}")
        expect(balance("b") == money("50.00"), f"B should be 50.00, is {balance('b')}")

    def overdraft_refused():
        s, b = call(base, "POST", f"/api/v1/accounts/{state['b']}/withdrawals",
                    {"amount": "1000.00", "description": "SMOKE TEST overdraft (must be refused)"})
        expect(s == 422, f"overdraft should be refused with 422, got {s}: {b}")
        expect(balance("b") == money("50.00"), f"B changed after a refused withdrawal: {balance('b')}")

    def statement():
        s, b = call(base, "GET", f"/api/v1/accounts/{state['a']}/transactions")
        expect(s == 200, f"statement returned {s}")
        types = {t.get("type") for t in (b or {}).get("content", [])}
        expect({"DEPOSIT", "TRANSFER_OUT"} <= types, f"statement is missing transactions, has {types}")

    def clean_up():
        # Empty both synthetic accounts and close them, so nothing is left open.
        for key in ("a", "b"):
            left = balance(key)
            if left > 0:
                s, b = call(base, "POST", f"/api/v1/accounts/{state[key]}/withdrawals",
                            {"amount": str(left), "description": "SMOKE TEST clean-up"})
                expect(s == 200, f"clean-up withdrawal on {key} returned {s}: {b}")
            s, b = call(base, "POST", f"/api/v1/accounts/{state[key]}/status?status=CLOSED")
            expect(s == 200 and b["status"] == "CLOSED", f"closing {key} returned {s}: {b}")

    step("health and database are UP", health)
    step("create a synthetic customer", create_customer)
    step("open two synthetic accounts", open_accounts)
    step("deposit updates the balance", deposit)
    step("transfer moves money between accounts", transfer)
    step("overdraft is refused (business rule)", overdraft_refused)
    step("statement lists the transactions", statement)
    step("clean up: empty and close the synthetic accounts", clean_up)

    failed = sum(r[1] == "failed" for r in results)
    skipped = sum(r[1] == "skipped" for r in results)
    cases = []
    for name, status, secs, msg in results:
        inner = ""
        if status == "failed":
            inner = f'<failure message="{escape(msg, {chr(34): "&quot;"})}">{escape(msg)}</failure>'
        elif status == "skipped":
            inner = f'<skipped message="{escape(msg)}"/>'
        cases.append(f'  <testcase classname="smoke.{a.env}" name="{escape(name)}" time="{secs:.3f}">{inner}</testcase>')
    with open(a.junit, "w") as f:
        f.write(f'<?xml version="1.0" encoding="UTF-8"?>\n'
                f'<testsuite name="smoke-{a.env}" tests="{len(results)}" failures="{failed}" skipped="{skipped}">\n'
                + "\n".join(cases) + "\n</testsuite>\n")

    print(f"SMOKE {'FAILED' if failed else 'PASSED'}: {len(results) - failed - skipped} passed, {failed} failed, {skipped} skipped")
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
