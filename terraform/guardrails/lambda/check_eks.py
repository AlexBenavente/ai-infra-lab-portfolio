"""Alert if any EKS cluster exists in the watched region.

EKS costs $0.10/cluster-hour and cannot be stopped -- only deleted. There is no
equivalent of stopping an EC2 instance, so no EventBridge rule can reduce the
bill; the only safe state is "no cluster". A forgotten cluster is ~$73/month,
more than twice this lab's entire budget.

This NOTIFIES. It deliberately does not delete. Automated destruction of a
Kubernetes cluster is far more dangerous than the cost it would prevent -- a
bug here would take out work in progress, and the blast radius of a wrong
delete is unbounded while the cost of a wrong alert is an email.
"""

import datetime
import os

import boto3

REGION = os.environ["WATCH_REGION"]
TOPIC_ARN = os.environ["TOPIC_ARN"]

HOURLY_RATE = 0.10


def lambda_handler(event, context):
    eks = boto3.client("eks", region_name=REGION)
    clusters = eks.list_clusters()["clusters"]

    if not clusters:
        return {"clusters": 0, "alerted": False}

    now = datetime.datetime.now(datetime.timezone.utc)
    lines = []
    total_hourly = 0.0

    for name in clusters:
        info = eks.describe_cluster(name=name)["cluster"]
        age_hours = (now - info["createdAt"]).total_seconds() / 3600
        total_hourly += HOURLY_RATE
        lines.append(
            f"  {name}\n"
            f"    status:  {info['status']}\n"
            f"    version: {info['version']}\n"
            f"    age:     {age_hours:.1f} hours\n"
            f"    cost so far: ~${age_hours * HOURLY_RATE:.2f} (control plane only)"
        )

    body = (
        f"{len(clusters)} EKS cluster(s) still running in {REGION}.\n\n"
        + "\n".join(lines)
        + f"\n\nBurn rate: ~${total_hourly:.2f}/hour, ~${total_hourly * 24 * 30:.0f}/month "
        f"if left up.\nNode and EBS costs are on top of this.\n\n"
        "If this was not deliberate:\n"
        "  cd ~/ai-infra-lab && make eks-down\n"
    )

    boto3.client("sns", region_name=REGION).publish(
        TopicArn=TOPIC_ARN,
        Subject=f"[ai-infra-lab] {len(clusters)} EKS cluster(s) still running",
        Message=body,
    )

    return {"clusters": len(clusters), "alerted": True}
