#!/usr/bin/env python3
"""Security audit of the running AWS environment (Pipeline 3).

Runs with the read-only role sss-gha-drift (ReadOnlyAccess + SecurityAudit).
Writes a Markdown report and a JSON file, exits 1 when a finding of status FAIL
exists that is not listed in security/accepted-findings.txt.

    security_report.py --region eu-north-1 --project sss --out security-report
"""
import argparse
import datetime
import json
import pathlib
import sys

import boto3
from botocore.exceptions import BotoCoreError, ClientError

FAIL, WARN, PASS, ACCEPTED = "FAIL", "WARN", "PASS", "ACCEPTED"
OPEN_CIDRS = {"0.0.0.0/0", "::/0"}


def finding(fid, title, status, detail=""):
    return {"id": fid, "title": title, "status": status, "detail": detail}


def load_accepted(path):
    accepted = {}
    p = pathlib.Path(path)
    if p.exists():
        for line in p.read_text().splitlines():
            line = line.strip()
            if line and not line.startswith("#") and "|" in line:
                fid, reason = (part.strip() for part in line.split("|", 1))
                accepted[fid] = reason
    return accepted


# ------------------------------------------------------------------ checks --

def check_s3(session, project, **_):
    s3 = session.client("s3")
    names = [b["Name"] for b in s3.list_buckets()["Buckets"] if b["Name"].startswith(project + "-")]
    if not names:
        return [finding("s3-buckets", "Project S3 buckets found", WARN, "no bucket starts with '%s-'" % project)]
    problems = []
    for name in names:
        try:
            cfg = s3.get_public_access_block(Bucket=name)["PublicAccessBlockConfiguration"]
            if not all(cfg.get(k) for k in ("BlockPublicAcls", "BlockPublicPolicy", "IgnorePublicAcls", "RestrictPublicBuckets")):
                problems.append("%s: public access block incomplete" % name)
        except ClientError:
            problems.append("%s: no public access block" % name)
        try:
            s3.get_bucket_encryption(Bucket=name)
        except ClientError:
            problems.append("%s: no default encryption" % name)
        if s3.get_bucket_versioning(Bucket=name).get("Status") != "Enabled":
            problems.append("%s: versioning is off" % name)
    return [finding("s3-hardening", "S3 buckets: private, encrypted, versioned (%d checked)" % len(names),
                    FAIL if problems else PASS, "; ".join(problems))]


def check_security_groups(session, project, **_):
    ec2 = session.client("ec2")
    groups = ec2.describe_security_groups(Filters=[{"Name": "tag:Project", "Values": [project]}])["SecurityGroups"]
    problems = []
    for sg in groups:
        for perm in sg.get("IpPermissions", []):
            cidrs = {r["CidrIp"] for r in perm.get("IpRanges", [])} | {r["CidrIpv6"] for r in perm.get("Ipv6Ranges", [])}
            if cidrs & OPEN_CIDRS:
                problems.append("%s allows %s from the whole internet" % (sg["GroupId"], perm.get("FromPort", "all ports")))
    return [finding("sg-open-ingress", "No security group opens a port to 0.0.0.0/0 (%d checked)" % len(groups),
                    FAIL if problems else PASS, "; ".join(problems))]


def check_instances(session, project, **_):
    ec2 = session.client("ec2")
    reservations = ec2.describe_instances(Filters=[
        {"Name": "tag:Project", "Values": [project]},
        {"Name": "instance-state-name", "Values": ["pending", "running"]}])["Reservations"]
    instances = [i for r in reservations for i in r["Instances"]]
    problems = []
    for inst in instances:
        iid = inst["InstanceId"]
        if inst.get("MetadataOptions", {}).get("HttpTokens") != "required":
            problems.append("%s: IMDSv2 not enforced" % iid)
        if inst.get("PublicIpAddress"):
            problems.append("%s: has a public IP" % iid)
    volumes = ec2.describe_volumes(Filters=[{"Name": "tag:Project", "Values": [project]}])["Volumes"]
    problems += ["%s: volume not encrypted" % v["VolumeId"] for v in volumes if not v["Encrypted"]]
    return [finding("ec2-hardening", "APP servers: IMDSv2, private, encrypted disks (%d servers)" % len(instances),
                    FAIL if problems else PASS, "; ".join(problems))]


def check_iam_root(session, **_):
    summary = session.client("iam").get_account_summary()["SummaryMap"]
    return [
        finding("iam-root-mfa", "Root user has MFA", PASS if summary.get("AccountMFAEnabled") else FAIL,
                "" if summary.get("AccountMFAEnabled") else "enable MFA on the root user"),
        finding("iam-root-access-keys", "Root user has no access keys",
                FAIL if summary.get("AccountAccessKeysPresent") else PASS,
                "delete the root access keys" if summary.get("AccountAccessKeysPresent") else ""),
    ]


def check_cloudtrail(session, project, **_):
    ct = session.client("cloudtrail")
    trails = ct.describe_trails()["trailList"]
    good = []
    for t in trails:
        status = ct.get_trail_status(Name=t["TrailARN"])
        if status.get("IsLogging") and t.get("LogFileValidationEnabled"):
            good.append(t["Name"])
    return [finding("cloudtrail", "CloudTrail is logging with log file validation", PASS if good else FAIL,
                    "" if good else "no trail is logging with validation (%d trails)" % len(trails))]


def check_dynamodb(session, project, **_):
    ddb = session.client("dynamodb")
    tables = [t for t in ddb.list_tables()["TableNames"] if t.startswith(project + "-")]
    problems = []
    for t in tables:
        pitr = ddb.describe_continuous_backups(TableName=t)["ContinuousBackupsDescription"]
        if pitr["PointInTimeRecoveryDescription"]["PointInTimeRecoveryStatus"] != "ENABLED":
            problems.append("%s: point-in-time recovery is off" % t)
    return [finding("dynamodb-backup", "DynamoDB tables have point-in-time recovery (%d)" % len(tables),
                    FAIL if problems else PASS, "; ".join(problems))]


def check_lambda(session, project, **_):
    lam = session.client("lambda")
    problems = []
    names = [f["FunctionName"] for f in lam.list_functions()["Functions"] if f["FunctionName"].startswith(project + "-")]
    for name in names:
        try:
            policy = json.loads(lam.get_policy(FunctionName=name)["Policy"])
        except ClientError:
            continue  # no resource policy at all
        for st in policy.get("Statement", []):
            principal = st.get("Principal")
            if principal in ("*", {"AWS": "*"}) and not st.get("Condition"):
                problems.append("%s: anyone can invoke it" % name)
    return [finding("lambda-public", "Lambda functions cannot be invoked by everybody (%d)" % len(names),
                    FAIL if problems else PASS, "; ".join(problems))]


def check_cloudfront(session, **_):
    cf = session.client("cloudfront")
    items = cf.list_distributions().get("DistributionList", {}).get("Items", [])
    problems = [d["Id"] for d in items if d["DefaultCacheBehavior"]["ViewerProtocolPolicy"] == "allow-all"]
    return [finding("cloudfront-https", "CloudFront redirects HTTP to HTTPS (%d distributions)" % len(items),
                    FAIL if problems else PASS, ", ".join(problems))]


def check_waf(session, project, **_):
    waf = session.client("wafv2")
    acls = [a for a in waf.list_web_acls(Scope="REGIONAL")["WebACLs"] if a["Name"].startswith(project + "-")]
    return [finding("waf", "A web application firewall protects the load balancer", PASS if acls else WARN,
                    "" if acls else "no WAF web ACL found (fine if enable_waf = false)")]


def check_alert_subscription(session, project, **_):
    sns = session.client("sns")
    topic = next((t["TopicArn"] for t in sns.list_topics()["Topics"] if t["TopicArn"].endswith(":%s-alerts" % project)), None)
    if not topic:
        return [finding("sns-alerts", "Alert topic exists", FAIL, "topic %s-alerts not found" % project)]
    subs = sns.list_subscriptions_by_topic(TopicArn=topic)["Subscriptions"]
    if not subs:
        return [finding("sns-alerts", "Alarms have a receiver", WARN,
                        "nobody is subscribed to %s-alerts: alarms only show in the CloudWatch console (set alert_email to change that)" % project)]
    confirmed = [s for s in subs if s["SubscriptionArn"].startswith("arn:")]
    return [finding("sns-alerts", "Alert e-mail subscription is confirmed", PASS if confirmed else FAIL,
                    "" if confirmed else "click the confirmation link in the AWS email")]


def info_cost(session, **_):
    """Informational only: month-to-date spend. Needs Cost Explorer to be enabled in the account."""
    today = datetime.date.today()
    start = today.replace(day=1)
    if start == today:
        return None
    try:
        res = session.client("ce", region_name="us-east-1").get_cost_and_usage(
            TimePeriod={"Start": start.isoformat(), "End": today.isoformat()},
            Granularity="MONTHLY", Metrics=["UnblendedCost"])
        amount = float(res["ResultsByTime"][0]["Total"]["UnblendedCost"]["Amount"])
        return "Month-to-date usage cost before credits: **%.2f USD** (up to yesterday)" % amount
    except (ClientError, BotoCoreError, IndexError, KeyError) as err:
        return "Month-to-date cost not available (%s)" % type(err).__name__


CHECKS = [check_s3, check_security_groups, check_instances, check_iam_root, check_cloudtrail,
          check_dynamodb, check_lambda, check_cloudfront, check_waf, check_alert_subscription]


def run(session, project, accepted):
    results = []
    for check in CHECKS:
        try:
            results += check(session, project=project)
        except (ClientError, BotoCoreError) as err:
            results.append(finding(check.__name__, "Check could not run: %s" % check.__name__, WARN, str(err)[:300]))
    for r in results:
        if r["status"] == FAIL and r["id"] in accepted:
            r["status"], r["detail"] = ACCEPTED, "%s (accepted: %s)" % (r["detail"], accepted[r["id"]])
    return results


def to_markdown(results, region, project, cost):
    icon = {PASS: "PASS", WARN: "WARN", FAIL: "FAIL", ACCEPTED: "ACCEPTED"}
    counts = {s: sum(r["status"] == s for r in results) for s in icon}
    lines = ["## Security audit of the live environment",
             "",
             "Project `%s`, region `%s`, %s UTC" % (project, region, datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d %H:%M")),
             "",
             "%d passed, %d failed, %d accepted risks, %d warnings" % (counts[PASS], counts[FAIL], counts[ACCEPTED], counts[WARN]),
             "",
             "| Status | Check | Detail |", "| --- | --- | --- |"]
    order = {FAIL: 0, WARN: 1, ACCEPTED: 2, PASS: 3}
    for r in sorted(results, key=lambda r: order[r["status"]]):
        lines.append("| %s | %s | %s |" % (icon[r["status"]], r["title"], r["detail"].replace("|", "/")))
    if cost:
        lines += ["", cost]
    return "\n".join(lines) + "\n"


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--region", default="eu-north-1")
    ap.add_argument("--project", default="sss")
    ap.add_argument("--accepted", default="security/accepted-findings.txt")
    ap.add_argument("--out", default="security-report", help="prefix of the .md and .json output files")
    args = ap.parse_args(argv)

    session = boto3.Session(region_name=args.region)
    results = run(session, args.project, load_accepted(args.accepted))
    report = to_markdown(results, args.region, args.project, info_cost(session))
    pathlib.Path(args.out + ".md").write_text(report)
    pathlib.Path(args.out + ".json").write_text(json.dumps(results, indent=2))
    print(report)
    return 1 if any(r["status"] == FAIL for r in results) else 0


if __name__ == "__main__":
    sys.exit(main())
