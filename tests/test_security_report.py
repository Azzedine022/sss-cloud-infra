import importlib.util
import pathlib

import boto3
import pytest
from moto import mock_aws

ROOT = pathlib.Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("security_report", ROOT / "scripts" / "security_report.py")
sr = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(sr)

REGION = "eu-north-1"


@pytest.fixture(autouse=True)
def aws_env(monkeypatch):
    for key in ("AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY"):
        monkeypatch.setenv(key, "testing")
    monkeypatch.setenv("AWS_DEFAULT_REGION", REGION)


@pytest.fixture
def session():
    with mock_aws():
        yield boto3.Session(region_name=REGION)


def by_id(results):
    return {r["id"]: r for r in results}


def test_bucket_without_hardening_fails(session):
    session.client("s3").create_bucket(Bucket="sss-open", CreateBucketConfiguration={"LocationConstraint": REGION})
    result = by_id(sr.check_s3(session, project="sss"))["s3-hardening"]
    assert result["status"] == sr.FAIL
    assert "sss-open" in result["detail"]


def test_hardened_bucket_passes(session):
    s3 = session.client("s3")
    s3.create_bucket(Bucket="sss-good", CreateBucketConfiguration={"LocationConstraint": REGION})
    s3.put_public_access_block(Bucket="sss-good", PublicAccessBlockConfiguration={
        "BlockPublicAcls": True, "BlockPublicPolicy": True, "IgnorePublicAcls": True, "RestrictPublicBuckets": True})
    s3.put_bucket_encryption(Bucket="sss-good", ServerSideEncryptionConfiguration={
        "Rules": [{"ApplyServerSideEncryptionByDefault": {"SSEAlgorithm": "AES256"}}]})
    s3.put_bucket_versioning(Bucket="sss-good", VersioningConfiguration={"Status": "Enabled"})
    assert by_id(sr.check_s3(session, project="sss"))["s3-hardening"]["status"] == sr.PASS


def test_security_group_open_to_world_fails(session):
    ec2 = session.client("ec2")
    vpc = ec2.create_vpc(CidrBlock="10.0.0.0/16")["Vpc"]["VpcId"]
    sg = ec2.create_security_group(GroupName="web", Description="web", VpcId=vpc,
                                   TagSpecifications=[{"ResourceType": "security-group",
                                                       "Tags": [{"Key": "Project", "Value": "sss"}]}])["GroupId"]
    ec2.authorize_security_group_ingress(GroupId=sg, IpPermissions=[
        {"IpProtocol": "tcp", "FromPort": 22, "ToPort": 22, "IpRanges": [{"CidrIp": "0.0.0.0/0"}]}])
    result = by_id(sr.check_security_groups(session, project="sss"))["sg-open-ingress"]
    assert result["status"] == sr.FAIL


def test_unconfirmed_alert_subscription_fails(session):
    # moto confirms e-mail subscriptions at once; real AWS reports "PendingConfirmation".
    class FakeSns:
        def list_topics(self):
            return {"Topics": [{"TopicArn": "arn:aws:sns:eu-north-1:1:sss-alerts"}]}

        def list_subscriptions_by_topic(self, TopicArn):
            return {"Subscriptions": [{"SubscriptionArn": "PendingConfirmation"}]}

    class FakeSession:
        def client(self, name):
            return FakeSns()

    assert by_id(sr.check_alert_subscription(FakeSession(), project="sss"))["sns-alerts"]["status"] == sr.FAIL


def test_topic_without_subscribers_is_only_a_warning(session):
    session.client("sns").create_topic(Name="sss-alerts")
    assert by_id(sr.check_alert_subscription(session, project="sss"))["sns-alerts"]["status"] == sr.WARN


def test_confirmed_alert_subscription_passes(session):
    sns = session.client("sns")
    arn = sns.create_topic(Name="sss-alerts")["TopicArn"]
    sns.subscribe(TopicArn=arn, Protocol="email", Endpoint="me@example.com")
    assert by_id(sr.check_alert_subscription(session, project="sss"))["sns-alerts"]["status"] == sr.PASS


def test_accepted_findings_do_not_fail_the_run(session):
    accepted = {"iam-root-mfa": "on purpose"}
    results = by_id(sr.run(session, "sss", accepted))
    assert results["iam-root-mfa"]["status"] == sr.ACCEPTED
    assert "on purpose" in results["iam-root-mfa"]["detail"]


def test_every_check_runs_on_an_empty_account(session):
    results = sr.run(session, "sss", {})
    assert len(results) >= len(sr.CHECKS)
    assert all(r["status"] in (sr.PASS, sr.WARN, sr.FAIL) for r in results)


def test_accepted_file_is_parsed(tmp_path):
    f = tmp_path / "a.txt"
    f.write_text("# comment\n\nsome-id | because reasons\n")
    assert sr.load_accepted(f) == {"some-id": "because reasons"}
    assert sr.load_accepted(tmp_path / "missing.txt") == {}
