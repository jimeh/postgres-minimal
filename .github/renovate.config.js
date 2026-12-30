// Configures the workflow update-tools.yml. docs/updates.md describes what it
// does. Dependabot updates the actions and the container images.
module.exports = {
  onboarding: false,
  requireConfig: "optional",
  branchPrefix: "update-tools/",
  enabledManagers: ["mise", "custom.regex"],
  // Without this, a run that stops early passes.
  exitCodeForErrors: true,
  // The last step of the workflow reads this.
  reportType: "file",
  reportPath: "/tmp/renovate-report.json",
  // There is no schedule here, because GitHub often starts a workflow hours
  // late, and a run outside the schedule would do nothing.
  prCreation: "immediate",
  semanticCommits: "enabled",
  semanticCommitType: "ci",
  semanticCommitScope: "deps",
  // Runs "mise lock --bump", which follows minimum_release_age in mise.toml.
  lockFileMaintenance: {
    enabled: true,
    schedule: ["at any time"],
    commitMessageTopic: "tools in mise.lock",
    commitMessageAction: "update",
  },
  // The version of the workflows, so that CI can read the lockfile. The first
  // manager below updates it too.
  constraints: { mise: "2026.12.12" },
  customManagers: [
    {
      customType: "regex",
      managerFilePatterns: [
        "/^\\.github/workflows/.+\\.yml$/",
        "/^\\.github/renovate\\.config\\.js$/",
      ],
      matchStrings: [
        'constraints: { mise: "(?<currentValue>[\\d.]+)" }',
        "uses: jdx/mise-action@.+\\n +with:\\n(?: +.+\\n)*? +version: (?<currentValue>\\S+)",
      ],
      depNameTemplate: "jdx/mise",
      datasourceTemplate: "github-releases",
      extractVersionTemplate: "^v(?<version>.+)$",
    },
    {
      customType: "regex",
      managerFilePatterns: ["/^\\.github/workflows/update-tools\\.yml$/"],
      matchStrings: ["renovate-version: (?<currentValue>\\S+)"],
      depNameTemplate: "renovatebot/renovate",
      datasourceTemplate: "github-releases",
    },
  ],
  packageRules: [
    {
      matchManagers: ["custom.regex"],
      groupName: "Mise and Renovate",
      minimumReleaseAge: "7 days",
      separateMajorMinor: false,
    },
    {
      // The maintenance of the lockfile updates these. Renovate 45 drops most of
      // their updates, because it takes "2" for a version older than 2.14.0.
      matchManagers: ["mise"],
      matchDepNames: ["*"],
      enabled: false,
    },
  ],
};
