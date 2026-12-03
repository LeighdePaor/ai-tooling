---
name: nsg-rules
description: "Design rules for Azure NSG rules: how priorities are scoped per subnet and per direction, why cross-subnet traffic needs a matching outbound and inbound rule, and when to use a service tag rather than a CIDR."
---

# NSG rules

- When planning NSG rules the priorities are specific to the subnet the rule is associated to
- Outbound and Inbound rules have separate tables
- rules are processed in order of priority from 200 - 4096
- priorities must not conflict on each firewall table
  - for example, subnet web01 can have an inbound rule priority 200 and an outbound rule priority 200
  - however it cannot have 2 inbound or outbound rules of priority 200
  - subnets web01 and data01 can both have a single inbound rule each of priority 200
- traffic rules between subnets need matching outgoing and inbound rules on the appropriate subnet, except for cloudflare-public-subnet-1 which already has a default allow traffic out to virtual network and internet tags
  - for example: a rule attached to subnet "backendin", allowing traffic inbound to subnet "backendin" on port 443 from subnet "frontendout" will also need a matching outbound rule attached to subnet "frontendout" allowing traffic out to subnet "backendin" on port 443
- for traffic to or from "the internet", use `service_tag = { tags = ["Internet"] }` by default; use `CIDRs = { addresses = ["0.0.0.0/0"] }` only when explicitly requested
- destination can be either subnet-based or service-tag-based, but only one destination type may be set per rule
  - destination = { subnets = ["backendin"] }
  - destination = { service_tag = { tags = ["Internet"] } }
- destination_port_ranges must use explicit numeric strings only (single ports like "443" or ranges like "1024-2048"); "*" is not allowed
- outbound rules that use destination service tags should be restricted to an approved outbound Azure service tag allowlist derived from Microsoft Azure service-tag documentation - <https://learn.microsoft.com/en-us/azure/virtual-network/service-tags-overview>
  