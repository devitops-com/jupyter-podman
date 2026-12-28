# shellcheck-sarif.jq: ShellCheck's findings (--format=json1) -> SARIF 2.1.0, for GitHub code scanning.
# Usage: shellcheck --format=json1 --external-sources FILE... | jq --arg version "$(...)" -f shellcheck-sarif.jq
def level: {"error": "error", "warning": "warning", "info": "note", "style": "note"}[.] // "warning";
.comments as $found
| {version: "2.1.0", "$schema": "https://json.schemastore.org/sarif-2.1.0.json",
   runs: [{
     tool: {driver: {name: "ShellCheck", version: $version, informationUri: "https://www.shellcheck.net",
       rules: ([$found[] | "SC\(.code)"] | unique
               | map({id: ., name: ., shortDescription: {text: .}, helpUri: "https://www.shellcheck.net/wiki/\(.)"}))}},
     results: [$found[] | {
       ruleId: "SC\(.code)", level: (.level | level), message: {text: .message},
       locations: [{physicalLocation: {
         artifactLocation: {uri: .file},
         region: {startLine: .line, startColumn: .column, endLine: .endLine, endColumn: .endColumn}}}]}]}]}
