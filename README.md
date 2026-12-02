# Auto Scaling Web Tier on AWS

A web tier that adds servers when traffic rises, removes them when it falls, and replaces any server that stops responding. It uses an Application Load Balancer, an EC2 launch template, an Auto Scaling Group, and a CPU target tracking policy, built and load-tested in the Mumbai region (`ap-south-1`).

**Stack:** Application Load Balancer · EC2 Auto Scaling · Launch Templates · Amazon CloudWatch · Amazon Linux 2023 · Nginx · IAM

---

## The problem

Take a small online shop or a college event site that runs on a single EC2 instance. It works on a quiet day and fails in predictable ways on a busy one:

| Problem | What it looks like in practice |
|---|---|
| **Traffic spikes** | One server reaches full CPU, pages slow down, and requests start timing out. |
| **Server failure** | If the instance or the application on it dies, the site is down until someone notices and replaces it by hand. |
| **Paying for the peak** | Sizing one big server for the busiest hour means paying for idle capacity the rest of the day. Sizing it small means failing at the peak. |
| **Servers that drift apart** | Machines set up by hand end up slightly different, so a replacement is never quite the same as the original. |
| **One location** | Everything sits in one Availability Zone, so a problem there takes the whole site down. |

## What this project delivers

| Problem | Solution in this project | Service |
|---|---|---|
| Traffic spikes | The group adds an instance when average CPU stays above 50% and the load balancer starts sending it traffic. | Auto Scaling target tracking, ALB |
| Server failure | The target group health check calls `/health.html`. An instance that fails is taken out of rotation and replaced. | ALB target group, ELB health checks in the Auto Scaling Group |
| Paying for the peak | The group runs 1 instance normally, grows to 2 under load, and shrinks again when load drops. | Auto Scaling Group (min 1, max 2) |
| Servers that drift apart | Every instance is built from the same launch template and user data script. | Launch template |
| One location | Requests are spread across instances in different Availability Zones. | ALB, Auto Scaling Group |

## Architecture

![Architecture diagram: users, Application Load Balancer, target group, Auto Scaling Group with EC2 instances, CloudWatch scaling](architecture/AutoScaling.drawio.png)

Users reach the load balancer, which forwards each request to a healthy instance registered in the target group. The Auto Scaling Group owns the instances. CloudWatch watches their average CPU, and the scaling policy changes the instance count to hold it near 50%. The launch template means every new instance comes up the same way.

## Implementation

All steps were done in the AWS console.

| Component | Configuration |
|---|---|
| Launch template | Amazon Linux 2023, `t3.micro`, 8 GiB encrypted gp3 root volume, detailed monitoring, IAM instance profile, user data script |
| Target group | Target type instances, HTTP on port 80, health check path `/health.html`, success code 200 |
| Load balancer | Internet-facing Application Load Balancer, IPv4, HTTP listener on port 80 forwarding to the target group |
| Auto Scaling Group | Minimum 1, desired 1, maximum 2. EC2 and ELB health checks. Health check grace period 120 seconds |
| Scaling policy | Target tracking, average CPU utilization 50%, instance warm-up 120 seconds, scale-in enabled |

### 1. Security groups

Two security groups separate the load balancer from the servers. The load balancer group accepts HTTP on port 80 from anywhere (`0.0.0.0/0`). The web server group accepts HTTP on port 80 and SSH on port 22.

### 2. Launch template

The template fixes everything about an instance except where it lands. The user data script, [`scripts/user-data.sh`](scripts/user-data.sh), does the setup at first boot:

- installs and starts Nginx
- reads the instance ID, type, Availability Zone, and private IP from the metadata service using IMDSv2 session tokens
- writes a home page showing that identity, so you can tell which instance answered a request
- creates `/health.html` for the health check, then validates the Nginx configuration and checks the health page locally

![Launch template](docs/images/01-launch-template.png)

### 3. Target group and load balancer

The target group probes `/health.html` and counts a response of 200 as healthy. The load balancer listens on port 80 and forwards to that target group.

| Target group | Application Load Balancer |
|---|---|
| ![Target group](docs/images/02-target-group.png) | ![Application Load Balancer](docs/images/03-application-load-balancer.png) |

### 4. Auto Scaling Group

The group uses the launch template, registers its instances with the target group, and uses both EC2 and ELB health checks. With ELB checks on, an instance that fails the load balancer's health check is replaced even if the EC2 instance itself is still running. The 120 second grace period gives a new instance time to install Nginx before health checks can fail it.

![Auto Scaling Group configuration](docs/images/04-auto-scaling-group.png)

With a desired capacity of 1, the group launched one instance. Opening the load balancer DNS name showed the page served by it.

![Page served through the load balancer](docs/images/05-alb-dns-page.png)

### 5. Target tracking policy

A target tracking policy on average CPU utilization with a target of 50%. Auto Scaling creates and manages the CloudWatch alarms for this policy itself.

![Scaling policy](docs/images/06-target-tracking-policy.png)

## Testing

### Scale out under load

I generated CPU load on the running instance with [`scripts/generate-cpu-load.sh`](scripts/generate-cpu-load.sh), which runs `stress-ng` with 2 workers at 95% load for 10 minutes:

```bash
./generate-cpu-load.sh start
./generate-cpu-load.sh status
```

CloudWatch showed average CPU rising above the 50% target, and the Auto Scaling Group launched a second instance.

| CloudWatch CPU | Auto Scaling activity |
|---|---|
| ![CloudWatch CPU graph](docs/images/07-cloudwatch-cpu.png) | ![Auto Scaling scale-out](docs/images/08-asg-scale-out.png) |

### Load distribution

With two instances running, [`scripts/verify-load-balancing.sh`](scripts/verify-load-balancing.sh) sends requests to the load balancer and counts which instance answered:

```bash
ALB_DNS=<ALB_DNS_NAME> ./verify-load-balancing.sh 20
```

The output has this shape:

```
Responses by instance and Availability Zone (20 requests):
  <n>    requests   <INSTANCE_ID_1>   ap-south-1b
  <n>    requests   <INSTANCE_ID_2>   ap-south-1a
```

The two instances sat in different Availability Zones and both served traffic.

| Instance 1 | Instance 2 |
|---|---|
| ![Response from instance 1](docs/images/09-load-balancing-instance-1.png) | ![Response from instance 2](docs/images/10-load-balancing-instance-2.png) |

### Scale in

When the load test ended, CPU dropped below the target and the group removed the extra instance, returning to its normal size.

### Self-healing

I made one instance fail its health check. The load balancer marked the target unhealthy and stopped sending it traffic. The Auto Scaling Group saw the unhealthy instance and started a replacement to keep the desired capacity.

<!-- TODO: add the exact command or action used to make the instance fail its health check. -->

| Unhealthy target | Replacement launched |
|---|---|
| ![Unhealthy target](docs/images/11-self-healing-unhealthy-target.png) | ![Replacement instance](docs/images/12-self-healing-replacement.png) |

## Security notes

- The root volume is encrypted, and the instances use an IAM instance profile instead of stored credentials.
- Instance metadata is read through IMDSv2 session tokens.
- The load balancer security group is the only part meant to face the internet.
- In this lab the web server group allowed HTTP and SSH. See the next section for how a production setup would tighten that.

## Limitations and next steps

1. **Match the Availability Zones.** The load balancer was enabled in two Availability Zones while the Auto Scaling Group could launch in three. The group's subnets should match the zones enabled on the load balancer, or instances in the extra zone will not receive traffic.
2. **Restrict instance access.** Allow HTTP to the instances only from the load balancer security group, and replace SSH with Session Manager.
3. **Add HTTPS.** An HTTPS listener with an ACM certificate, and a redirect from HTTP.
4. **Private subnets.** Run the instances in private subnets behind the load balancer, with NAT or VPC endpoints for outbound access.
5. **Alerts.** Send scaling and health events to an SNS topic.
6. **Rollouts.** Use instance refresh to roll out launch template changes gradually.
7. **Infrastructure as code.** Rebuild the stack in Terraform or CDK so it deploys and tears down with one command.

## Lessons learned

- A dedicated `/health.html` gives the load balancer a simple, cheap check that does not depend on the home page.
- ELB health checks on the Auto Scaling Group are what turn "the load balancer noticed" into "the instance was replaced".
- The health check grace period matters. A new instance needs time to install Nginx, and without the grace period it could be marked unhealthy before it finishes booting.
- Target tracking scales in more slowly than it scales out, on purpose. The scale-in alarm waits for a sustained period of low CPU, so the group does not shrink the moment the load stops.
- Detailed monitoring gives CloudWatch one-minute data, which lets scaling react faster.
- The policy's CloudWatch alarms are managed by Auto Scaling, so they should not be edited by hand.

## Cost and cleanup

The main cost drivers are the Application Load Balancer (billed per hour while it exists), the EC2 instances, and detailed monitoring. Capping the group at 2 `t3.micro` instances keeps the lab small. Check current AWS pricing before you leave anything running.

After collecting your evidence, clean up in this order:

1. Delete the Auto Scaling Group, which also terminates its instances.
2. Delete the Application Load Balancer.
3. Delete the target group.
4. Delete the launch template.
5. Delete the security groups once nothing depends on them.
6. Check the EC2 console for leftover instances or volumes.

## Repository structure

```
.
├── README.md
├── architecture/
│   └── AutoScaling.drawio.png
├── docs/
│   └── images/             screenshots referenced above
└── scripts/
    ├── user-data.sh
    ├── generate-cpu-load.sh
    └── verify-load-balancing.sh
```

## References

- [Amazon EC2 Auto Scaling documentation](https://docs.aws.amazon.com/autoscaling/)
- [Elastic Load Balancing documentation](https://docs.aws.amazon.com/elasticloadbalancing/)
- [Amazon CloudWatch documentation](https://docs.aws.amazon.com/AmazonCloudWatch/)

## Author

Giriraj Baheti