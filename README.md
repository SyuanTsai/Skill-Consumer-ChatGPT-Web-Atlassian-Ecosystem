# ChatGPT Web Skill Consumer — Atlassian Ecosystem

This thin repository maps one-to-one to `Skill-Atlassian-Ecosystem`. It may contain only ChatGPT Web host adapter metadata, central immutable snapshot references, Web selection, validation, and acceptance evidence for Skills owned by that source repository.

`Skill-Atlassian-Ecosystem/skills/<id>/**` remains the sole maintained Skill package source. This repository must not contain a copied or rewritten `SKILL.md`, independently editable source pin, or Skills from another source repository.

## Capability tracks

Connector and REST API capabilities are developed and accepted separately even when the source Skill supports both paths.

### ChatGPT Web connector track

Only these Skills are conditional Web candidates:

- `work-with-jira`, using an authorized Atlassian Connector or Rovo connection to the exact Jira site.
- `publish-requirements-to-confluence`, using an authorized Confluence Connector that supports the exact requested reads and writes.

Web acceptance must exercise the connector path directly. A missing or insufficient connector fails closed; the Web adapter must not fall back to API tokens, local environment variables, PowerShell helpers, or a local Git checkout. Neither candidate is Web-approved until its actual connector workflow has passed host acceptance.

### Local REST API track

These Skills remain local-only and are excluded from Web selection:

- `configure-jira-api-access`
- `configure-confluence-api-access`
- `configure-bitbucket-api-access`
- `review-bitbucket-pull-request`

The three configuration Skills manage local credentials, environment inheritance, PowerShell validation, and host reload behavior. `review-bitbucket-pull-request` requires a verified local Git fetch and merge-base diff in addition to Bitbucket metadata. Their source packages remain available to local consumers through the central Catalog and Lock.

This split is a host-capability selection, not a fork of the source workflow. Connector and REST behavior continue to be maintained in the canonical source repository.
