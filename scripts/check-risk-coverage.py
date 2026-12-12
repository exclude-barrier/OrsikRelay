#!/usr/bin/env python3
"""Check JaCoCo line and branch coverage for security and run-state code."""

import argparse
from xml.etree import ElementTree

PREFIX = "io/github/excludebarrier/orsikrelay/"
FLOORS = {
    "domain/run": {"LINE": 88, "BRANCH": 80},
    "network": {"LINE": 85, "BRANCH": 80},
    "data/message": {"LINE": 90, "BRANCH": 82},
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("report", help="JaCoCo report.xml")
    args = parser.parse_args()
    packages = {
        package.get("name"): package for package in ElementTree.parse(args.report).getroot().findall("package")
    }
    failed = False
    for area, floors in FLOORS.items():
        package = packages.get(PREFIX + area)
        counters = {} if package is None else {counter.get("type"): counter for counter in package.findall("counter")}
        for metric, minimum in floors.items():
            counter = counters.get(metric)
            if counter is None:
                print(f"{area} {metric}: missing coverage counter")
                failed = True
                continue
            covered = int(counter.attrib["covered"])
            total = covered + int(counter.attrib["missed"])
            if total <= 0:
                print(f"{area} {metric}: empty coverage counter")
                failed = True
                continue
            passed = 100 * covered >= minimum * total
            print(f"{area} {metric}: {100 * covered / total:.2f}% (minimum {minimum}%) "
                  f"{'PASS' if passed else 'FAIL'}")
            failed |= not passed
    return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())
