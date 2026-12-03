---
name: subnet-masks
description: "How to size Azure subnet masks to optimise IP use and avoid address exhaustion, including the two-subnet requirement (private endpoint plus outbound integration) for a fully secured App Service deployment."
---

# Planning subnet masks to optimise IP use and avoid address exhaustion

Some common Azure resources deployed to subnet require careful calculation of subnet mask

## Azure App Service

Azure app service requires 2 subnets for a fully secured deployment:

- 1 subnet for a private endpoint to handle the incoming traffic to the app service
- 1 subnet for integrating outbound traffic from the app service

These are sized as follows:

- incoming subnet only needs 1 IP address for the private endpoint
  - the smallest usable subnet mask is /29 which gives us 8 IP addresses
  - Azure consumes 5 IP addresses for system services in every subnet, leaving 3 available IP addresses
  - 1 of these addresses will be consumed by the private endpoint
- outgoing subnet needs double the IP addresses as app service instances configured for scale out
  - for example: an app service is configured to scale out to 5 instances
  - the subnet will need a minimum of 10 available IP addresses to support any decisions to scale up because Azure copies running workloads when scaling up, doubling the number of instances temporarily
  - the smallest usable subnet mask is /28 which gives us 16 IP addresses
  - Azure consumes 5 IP addresses for system services in every subnet, leaving 11 available IP addresses
  - 5 of these addresses will be consumed in the event of scale-out to maximum set, 10 in the event of scale out to max and a decision to scale up being implemented

## Adding New Subnets

When adding subnets, preserve existing allocations, avoid overlaps, and allocate new ranges from unused space in the VNet CIDR. Keep an up-to-date inventory of subnet allocations before introducing additional subnets.
Treat 85% utilisation of the vnet's available IP addresses as a capacity-planning threshold and review subnet allocations before adding further resources.

## Other resources to be added to this file as they are deployed
