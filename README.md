# ChatGPT Web Skill Consumer — Atlassian Ecosystem

This thin repository maps one-to-one to `Skill-Atlassian-Ecosystem`. It may contain only ChatGPT Web host adapter metadata, central immutable snapshot references, Web selection, validation, and acceptance evidence for Skills owned by that source repository.

`Skill-Atlassian-Ecosystem/skills/<id>/**` remains the sole maintained Skill package source. This repository must not contain a copied or rewritten `SKILL.md`, independently editable source pin, or Skills from another source repository.

The fixed group allowlist contains only `work-with-jira` and is declared in `catalog/group-selection.json`. Other Atlassian Skills, setup Skills, `review-agent-skills`, Knowledge Content Skills and Darktide Skills are out of scope. A Local REST dependency such as `configure-jira-api-access` remains in the source and central conditional dependency model; it is not copied into this Web consumer or added to its allowlist.

The selection file distinguishes the immutable current production authority from the unmerged SYP-221 exploration candidate. It does not maintain a source pin: the source revision must be resolved from the selected central Lock. SYP-224 remains blocked by SYP-159, so the Connector／Local REST branch has not been changed or accepted here. Only an approved and merged central full SHA after the applicable source migration, conformance, release and approval gates can become a production Web selection.
