{{/*
Expand the name of the chart.
*/}}
{{- define "helm-framework.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
*/}}
{{- define "helm-framework.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "helm-framework.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "helm-framework.labels" -}}
helm.sh/chart: {{ include "helm-framework.chart" . }}
{{ include "helm-framework.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- /* Legacy bare `app` label kept only because helm-framework.values.affinity's podAntiAffinity selector matches on it. */}}
app: {{ include "helm-framework.name" . }}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "helm-framework.selectorLabels" -}}
app.kubernetes.io/name: {{ include "helm-framework.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
Create the name of the service account to use
*/}}
{{- define "helm-framework.serviceAccountName" -}}
{{- if (.Values.serviceAccount).name }}
{{- (.Values.serviceAccount).name }}
{{- else if or ((.Values.serviceAccount).create) (include "helm-framework.waitFor.active" .) }}
{{- include "helm-framework.fullname" . }}
{{- else }}
{{- "default" }}
{{- end }}
{{- end }}

{{- define "helm-framework.rbac.roleName" -}}
{{- (.Values.rbac).roleName | default (printf "%s-role" (include "helm-framework.fullname" .)) }}
{{- end -}}

{{/*
Returns "true" when at least one enabled job is flagged with waitForIt, or
when the native Liquibase migration is enabled and not opted out of waiting.
Used to auto-provision RBAC so the wait-for-job init container can read jobs.

liquibase.waitForIt defaults to TRUE, so the check is "key absent OR truthy" —
`and $lb.enabled $lb.waitForIt` would wrongly skip the wait whenever a chart
enables liquibase without restating waitForIt.
*/}}
{{- define "helm-framework.waitFor.active" -}}
{{- $active := false -}}
{{- range $index, $job := .Values.jobs -}}
{{- if and $job.enabled $job.waitForIt -}}
{{- $active = true -}}
{{- end -}}
{{- end -}}
{{- $lb := (.Values.liquibase | default dict) -}}
{{- if and $lb.enabled (or (not (hasKey $lb "waitForIt")) $lb.waitForIt) -}}
{{- $active = true -}}
{{- end -}}
{{- if $active }}true{{- end -}}
{{- end -}}

{{- define "helm-framework.secret-env-name" -}}
{{- include "helm-framework.fullname" . }}-secret-env
{{- end }}

{{- define "helm-framework.secret-app-settings" -}}
{{- include "helm-framework.fullname" . }}-app-settings
{{- end }}

{{/*
Secret name for a sidecar's appSettings. Expects a dict: { root, name }.
*/}}
{{- define "helm-framework.secret-sidecar-app-settings" -}}
{{- printf "%s-%s-app-settings" (include "helm-framework.fullname" .root) .name | trunc 63 | trimSuffix "-" -}}
{{- end }}

{{/*
Secret name for a sidecar's envVarsFromSecret. Expects a dict: { root, name }.
*/}}
{{- define "helm-framework.secret-sidecar-env-name" -}}
{{- printf "%s-%s-secret-env" (include "helm-framework.fullname" .root) .name | trunc 63 | trimSuffix "-" -}}
{{- end }}

{{/*
Canonical `env` list for any of the chart's envVars keys. Every consumer goes
through this so the two accepted shapes behave identically everywhere:

  envVars:                    envVars:
    - name: TZ                  TZ: Europe/Stockholm
      value: Europe/Stockholm

The list form is passed through untouched — it is the only shape that can carry
`valueFrom`, and its authored order is preserved. The map form is emitted sorted
by name (Go template map iteration), and its values are coerced to strings,
since a container's env value must be a string and `PORT: 8080` is the obvious
thing to write. The map form exists because Helm replaces lists wholesale when
merging values files but merges maps key by key, so a deployment-time overlay
can add, override or (with a null value) drop a single variable without
restating the chart's whole list.

Expects the raw value of an envVars key. Renders a YAML array, or nothing at all
when there are no variables — callers use `with` to decide whether to emit the
`env:` key, and can `fromYamlArray` the result when they need to merge further.
*/}}
{{- define "helm-framework.envVars.list" -}}
{{- if kindIs "map" . -}}
{{- $env := list -}}
{{- range $name, $value := . -}}
{{- $env = append $env (dict "name" $name "value" (toString $value)) -}}
{{- end -}}
{{- if $env -}}
{{- toYaml $env -}}
{{- end -}}
{{- else -}}
{{- with . -}}
{{- toYaml . -}}
{{- end -}}
{{- end -}}
{{- end }}

{{/*
Plain `env` list for a sidecar container: the release-wide envVars, minus every name
the sidecar redefines, followed by the sidecar's own envVars. Names the sidecar
sources from its own Secret are dropped from the list too — a container's `env`
always beats `envFrom`, so a release-wide entry left in place would shadow the
sidecar's Secret value. Expects a dict: { root, sidecar }.
Renders nothing when the sidecar ends up with no plain env vars at all.
*/}}
{{- define "helm-framework.sidecar.env" -}}
{{- $sc := .sidecar -}}
{{- $scEnv := include "helm-framework.envVars.list" $sc.envVars | fromYamlArray -}}
{{- $rootEnv := include "helm-framework.envVars.list" .root.Values.envVars | fromYamlArray -}}
{{- $overridden := dict -}}
{{- range $scEnv -}}
{{- $_ := set $overridden .name true -}}
{{- end -}}
{{- range $key, $value := ($sc.envVarsFromSecret | default dict) -}}
{{- $_ := set $overridden $key true -}}
{{- end -}}
{{- $env := list -}}
{{- range $rootEnv -}}
{{- if not (hasKey $overridden .name) -}}
{{- $env = append $env . -}}
{{- end -}}
{{- end -}}
{{- range $scEnv -}}
{{- $env = append $env . -}}
{{- end -}}
{{- if $env -}}
{{- toYaml $env -}}
{{- end -}}
{{- end }}

{{/*
Container/Service port name for a sidecar. Expects the sidecar entry (uses .name).
Port names are limited to 15 chars, so the sidecar name must stay short and unique.
*/}}
{{- define "helm-framework.sidecar.portName" -}}
{{- printf "sc-%s" .name | trunc 15 | trimSuffix "-" -}}
{{- end }}

{{- define "helm-framework.secret-scripts" -}}
{{- include "helm-framework.fullname" . }}-secret-scripts
{{- end }}

{{- define "helm-framework.secret-authorities" -}}
{{- include "helm-framework.fullname" . }}-secret-authorities
{{- end }}

{{- define "helm-framework.secret-tls" -}}
{{- include "helm-framework.fullname" . }}-tls
{{- end }}

{{- define "helm-framework.is-flag-enabled-default-true" -}}
{{- if and . (hasKey . "enabled") -}}
{{- .enabled -}}
{{- else -}}
{{- printf "true" }}
{{- end -}}
{{- end -}}

{{/*
Container probes (startup/liveness/readiness).
Expects a dict: { healthChecks, portName, scheme }.
Renders nothing when healthChecks.enabled is explicitly false (default: enabled).
*/}}
{{- define "helm-framework.probes" -}}
{{- $hc := .healthChecks -}}
{{- $port := .portName -}}
{{- $scheme := .scheme -}}
{{- if eq (include "helm-framework.is-flag-enabled-default-true" $hc) "true" -}}
startupProbe:
  httpGet:
    path: {{ (($hc).startupProbe).path | default "/health/startup" }}
    port: {{ $port }}
    scheme: {{ $scheme }}
  periodSeconds: {{ (($hc).startupProbe).periodSeconds | default 5 }}
  failureThreshold: {{ (($hc).startupProbe).failureThreshold | default 30 }}
  successThreshold: {{ (($hc).startupProbe).successThreshold | default 1 }}
  initialDelaySeconds: {{ dig "initialDelaySeconds" 10 (($hc).startupProbe | default dict) }}
  timeoutSeconds: {{ (($hc).startupProbe).timeoutSeconds | default 3 }}
livenessProbe:
  httpGet:
    path: {{ (($hc).livenessProbe).path | default "/health/liveness" }}
    port: {{ $port }}
    scheme: {{ $scheme }}
  periodSeconds: {{ (($hc).livenessProbe).periodSeconds | default 10 }}
  failureThreshold: {{ (($hc).livenessProbe).failureThreshold | default 10 }}
  successThreshold: {{ (($hc).livenessProbe).successThreshold | default 1 }}
  initialDelaySeconds: {{ dig "initialDelaySeconds" 1 (($hc).livenessProbe | default dict) }}
  timeoutSeconds: {{ (($hc).livenessProbe).timeoutSeconds | default 3 }}
readinessProbe:
  httpGet:
    path: {{ (($hc).readinessProbe).path | default "/health/readiness" }}
    port: {{ $port }}
    scheme: {{ $scheme }}
  periodSeconds: {{ (($hc).readinessProbe).periodSeconds | default 10 }}
  failureThreshold: {{ (($hc).readinessProbe).failureThreshold | default 3 }}
  successThreshold: {{ (($hc).readinessProbe).successThreshold | default 1 }}
  initialDelaySeconds: {{ dig "initialDelaySeconds" 1 (($hc).readinessProbe | default dict) }}
  timeoutSeconds: {{ (($hc).readinessProbe).timeoutSeconds | default 3 }}
{{- end }}
{{- end }}

{{/*
KEDA helper functions
*/}}
{{- define "helm-framework.keda.trigger-auth-name" -}}
{{- .Values.keda.triggerAuthentication.name | default (printf "%s-trigger-auth" (include "helm-framework.fullname" .)) }}
{{- end }}

{{- define "helm-framework.keda.scaled-object-name" -}}
{{- include "helm-framework.fullname" . }}-scaledobject
{{- end }}

{{/*
Convert to pretty JSON without HTML-escaping special URL characters.
Helm's toPrettyJson uses Go's encoding/json which escapes &, <, > for HTML safety.
*/}}
{{- define "helm-framework.toPrettyJsonRaw" -}}
{{- . | toPrettyJson | replace "\\u0026" "&" | replace "\\u003c" "<" | replace "\\u003e" ">" -}}
{{- end -}}

{{/*
No security-context defaults are forced here. Any hardened baseline
(runAsNonRoot, readOnlyRootFilesystem, allowPrivilegeEscalation, dropped
capabilities, seccompProfile, ...) requires knowing the target image's user
and platform (vanilla Kubernetes vs. OpenShift's per-namespace SCC UID
ranges), which this chart can't assume for every consumer/image. These
helpers just pass through whatever the consumer sets in
podSecurityContext/securityContext, rendering `{}` when nothing is set, so
the chart works out of the box on vanilla Kubernetes and OpenShift alike.
Consumers that want a hardened posture set the fields themselves, e.g.
`securityContext: { runAsNonRoot: true, runAsUser: 1000, readOnlyRootFilesystem: true }`.
*/}}
{{- define "helm-framework.podSecurityContext" -}}
{{- (. | default dict) | toYaml -}}
{{- end -}}

{{- define "helm-framework.securityContext" -}}
{{- (. | default dict) | toYaml -}}
{{- end -}}

{{- define "helm-framework.keda.is-enabled" -}}
{{- if and (.Values.keda) (.Values.keda.enabled) -}}
{{- printf "true" }}
{{- else -}}
{{- printf "false" }}
{{- end -}}
{{- end -}}

{{/*
Liquibase resource names. Everything derives from
<fullname>-<liquibase.name> so the Job, its ConfigMaps, and its Secret stay
grouped and predictable.
*/}}
{{- define "helm-framework.liquibase.name" -}}
{{- (.Values.liquibase).name | default "liquibase" }}
{{- end }}

{{- define "helm-framework.liquibase.job-name" -}}
{{- include "helm-framework.fullname" . }}-{{ include "helm-framework.liquibase.name" . }}
{{- end }}

{{- define "helm-framework.liquibase.changelog-configmap-name" -}}
{{- include "helm-framework.liquibase.job-name" . }}-changelog
{{- end }}

{{- define "helm-framework.liquibase.migrations-configmap-name" -}}
{{- include "helm-framework.liquibase.job-name" . }}-migrations
{{- end }}

{{- define "helm-framework.liquibase.env-secret-name" -}}
{{- include "helm-framework.liquibase.job-name" . }}-env
{{- end }}

{{/*
The changelog's ConfigMap key, which is also the volume subPath. Derived from
changelog.mountPath's basename so the ConfigMap, the mount, and
LIQUIBASE_SEARCH_PATH can never disagree.
*/}}
{{- define "helm-framework.liquibase.changelog-key" -}}
{{- base (((.Values.liquibase).changelog).mountPath | default "/liquibase/changelog.xml") }}
{{- end }}

{{/*
Returns "true" when at least one migration file resolves, from either
migrations.paths globs or the inline migrations.files map. Used to decide
whether the migrations ConfigMap, volume, and mount are rendered at all — a
self-contained changelog needs none of them.
*/}}
{{- define "helm-framework.liquibase.has-migrations" -}}
{{- $found := false -}}
{{- if ((.Values.liquibase).migrations).files -}}
{{- $found = true -}}
{{- end -}}
{{- range $pattern := ((.Values.liquibase).migrations).paths -}}
{{- if $.Files.Glob $pattern -}}
{{- $found = true -}}
{{- end -}}
{{- end -}}
{{- if $found }}true{{- end -}}
{{- end }}

{{/*
The migrations ConfigMap's keys, space separated: basenames of the globbed
files and names of the inline ones.
*/}}
{{- define "helm-framework.liquibase.migration-names" -}}
{{- $names := keys (((.Values.liquibase).migrations).files | default dict) -}}
{{- range $pattern := ((.Values.liquibase).migrations).paths -}}
{{- range $path, $_ := $.Files.Glob $pattern -}}
{{- $names = append $names (base $path) -}}
{{- end -}}
{{- end -}}
{{- $names | uniq | sortAlpha | join " " -}}
{{- end }}

{{/*
The JDBC URL. Two mutually exclusive ways to supply it, both fully in the
chart author's hands — the framework ships no per-engine defaults, so adding
or renaming a driver is never a breaking change here:

  database.url          a literal JDBC URL, rendered through `tpl` so it can
                        reference other values. Total control: any driver, any
                        vendor-specific parameter, credentials embedded if the
                        driver demands it.
  database.urlTemplate  a template with NAMED placeholders `{host}`, `{port}`
                        and `{name}`. Keeps host/port/name as separate values
                        so a per-environment overlay can change just the host.

Placeholders are named rather than positional on purpose. An earlier revision
used printf `%s` verbs, which are filled in argument order: a template written
`jdbc://%s/%s:%s` meaning name/host/port silently received host/port/name,
producing a syntactically valid URL that only failed when the migration tried
to connect. Named placeholders cannot be mis-ordered, and each is optional —
use only the ones your driver's URL actually needs.

`url` wins when both are set.
*/}}
{{- define "helm-framework.liquibase.url" -}}
{{- $db := ((.Values.liquibase).database | default dict) -}}
{{- if $db.url -}}
{{- tpl $db.url . -}}
{{- else -}}
{{- $url := $db.urlTemplate | toString -}}
{{- $url = $url | replace "{host}" ($db.host | toString) -}}
{{- $url = $url | replace "{port}" ($db.port | toString) -}}
{{- $url = $url | replace "{name}" ($db.name | toString) -}}
{{- $url -}}
{{- end -}}
{{- end }}

{{/*
The placeholder names `database.urlTemplate` understands. Single source of
truth shared by the URL composer above and the validation in
_values-validation.tpl, so an added placeholder cannot be accepted by one and
rejected by the other.
*/}}
{{- define "helm-framework.liquibase.urlTemplate.placeholders" -}}
host port name
{{- end }}

{{/*
The Liquibase Job container's env list, at relative indent 0.

The URL is a plain value: a connection target is not a credential, and keeping
it in the pod spec makes `kubectl describe job` diagnostic. Only the username
and password are Secret-sourced — from the generated Secret, or from
database.existingSecret when that is set.

LIQUIBASE_SEARCH_PATH is the changelog mount's directory, so the default
`--changeLogFile=changelog.xml` keeps resolving even if mountPath is changed.
*/}}
{{- define "helm-framework.liquibase.env" -}}
{{- $db := ((.Values.liquibase).database | default dict) -}}
{{- $existing := ($db.existingSecret | default dict) -}}
{{- $changelogMount := (((.Values.liquibase).changelog).mountPath | default "/liquibase/changelog.xml") -}}
- name: LIQUIBASE_COMMAND_URL
  value: {{ include "helm-framework.liquibase.url" . | quote }}
{{- if $existing.name }}
- name: LIQUIBASE_COMMAND_USERNAME
  valueFrom:
    secretKeyRef:
      name: {{ tpl $existing.name . | quote }}
      key: {{ $existing.usernameKey | default "username" | quote }}
- name: LIQUIBASE_COMMAND_PASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ tpl $existing.name . | quote }}
      key: {{ $existing.passwordKey | default "password" | quote }}
{{- else }}
- name: LIQUIBASE_COMMAND_USERNAME
  valueFrom:
    secretKeyRef:
      name: {{ include "helm-framework.liquibase.env-secret-name" . | quote }}
      key: LIQUIBASE_COMMAND_USERNAME
- name: LIQUIBASE_COMMAND_PASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ include "helm-framework.liquibase.env-secret-name" . | quote }}
      key: LIQUIBASE_COMMAND_PASSWORD
{{- end }}
- name: LIQUIBASE_LOG_LEVEL
  value: {{ (((.Values.liquibase).log).level | default "INFO") | quote }}
- name: LIQUIBASE_SEARCH_PATH
  value: {{ dir $changelogMount | quote }}
{{- with (.Values.liquibase).extraEnvVars }}
{{ tpl (toYaml .) $ | trim }}
{{- end }}
{{- end }}
