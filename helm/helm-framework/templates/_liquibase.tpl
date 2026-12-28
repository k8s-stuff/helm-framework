{{- define "helm-framework.liquibase.image" -}}
{{- $lb := .Values.liquibase -}}
{{ ($lb.image).repository | default "liquibase/liquibase" }}:{{ ($lb.image).tag | default "5.0" }}
{{- end }}

{{/*
The lpm packages (JDBC drivers) to install before the migration, space
separated; empty when there is nothing to install. An explicit
`liquibase.drivers` list is used as it is. With "auto" the driver follows from
the JDBC URL, but only where the image is known to lack it: the official image
(or a mirror of it) from 5.0 on, which dropped the drivers 4.x bundled. "auto"
also steps aside when the chart author mounts their own /liquibase/lib.
*/}}
{{- define "helm-framework.liquibase.drivers" -}}
{{- $lb := .Values.liquibase -}}
{{- if kindIs "slice" $lb.drivers -}}
{{- join " " $lb.drivers -}}
{{- else if eq ($lb.drivers | default "auto" | toString) "auto" -}}
{{- $image := include "helm-framework.liquibase.image" . -}}
{{- $ownLib := false -}}
{{- range $lb.volumeMounts -}}
{{- if eq (.mountPath | default "" | trimSuffix "/") "/liquibase/lib" -}}
{{- $ownLib = true -}}
{{- end -}}
{{- end -}}
{{- if and (regexMatch "(^|/)liquibase/liquibase:" $image) (not (regexMatch "liquibase/liquibase:[0-4]([.@-]|$)" $image)) (not $ownLib) -}}
{{- $packages := dict "postgresql" "postgresql" "sqlserver" "mssql" "mariadb" "mariadb" "mysql" "mysql" "oracle" "oracle-ojdbc11" "sqlite" "sqlite" "db2" "db2" "snowflake" "snowflake" "firebirdsql" "firebird" "firebird" "firebird" -}}
{{- $scheme := regexFind "^jdbc:[a-z0-9]+" (include "helm-framework.liquibase.url" .) | trimPrefix "jdbc:" -}}
{{- get $packages $scheme -}}
{{- end -}}
{{- else -}}
{{- fail (printf "liquibase.drivers must be \"auto\" or a list of lpm package names (e.g. [postgresql]), got %q." ($lb.drivers | toString)) -}}
{{- end -}}
{{- end }}

{{/*
The native Liquibase migration Job. A pre-install/pre-upgrade hook at weight
-10 — after the changelog/migrations ConfigMaps and the credentials Secret at
-20, and before the release's own manifests — so the migration runs ahead of
the Deployment. `before-hook-creation` deletion means a re-run replaces the
previous Job rather than colliding with it.

Pod-spec fragments are shared with the `jobs[]` Job via _job-partials.tpl; see
the spec's "Refactor: shared Job partials" section for why this template is
standalone rather than a synthetic jobs[] entry.
*/}}
{{- define "helm-framework.deployment.liquibase" -}}
{{- if (.Values.liquibase).enabled -}}
{{- $lb := .Values.liquibase -}}
{{- $res := ($lb.resources | default .Values.resources) -}}
{{- $changelogMount := ($lb.changelog).mountPath | default "/liquibase/changelog.xml" -}}
{{- $changelogKey := include "helm-framework.liquibase.changelog-key" . -}}
{{- $drivers := include "helm-framework.liquibase.drivers" . -}}
{{- /* The library's values.yaml does not reach the consuming chart. Without this
fallback the image runs its default `--help` and the Job succeeds without migrating. */ -}}
{{- $command := $lb.command -}}
{{- $args := $lb.args -}}
{{- if not (or $command $args) -}}
{{- $command = list "liquibase" -}}
{{- $args = list "update" (printf "--changeLogFile=%s" $changelogKey) -}}
{{- end -}}
{{- $hasMigrations := eq (include "helm-framework.liquibase.has-migrations" .) "true" -}}
apiVersion: batch/v1
kind: Job
metadata:
  name: {{ include "helm-framework.liquibase.job-name" . }}
  annotations:
    helm.sh/hook: pre-upgrade, pre-install
    helm.sh/hook-delete-policy: before-hook-creation
    helm.sh/hook-weight: "-10"
  labels:
    job: {{ include "helm-framework.liquibase.job-name" . }}
    {{- include "helm-framework.labels" . | nindent 4 }}
spec:
  backoffLimit: {{ $lb.backoffLimit | default 6 | int }}
  template:
    metadata:
      annotations:
        {{- include "helm-framework.job.podAnnotations" . | trim | nindent 8 }}
      labels:
        {{- include "helm-framework.job.podLabels" . | trim | nindent 8 }}
    spec:
      {{- with .Values.imagePullSecrets }}
      imagePullSecrets:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      serviceAccountName: {{ include "helm-framework.serviceAccountName" . }}
      {{- with .Values.podSecurityContext }}
      securityContext:
        {{- toYaml . | nindent 8 }}
      {{- end }}
      restartPolicy: {{ $lb.restartPolicy | default "OnFailure" }}
      {{- if or ((.Values.initContainer).caBundle).enabled $drivers }}
      initContainers:
        {{- if ((.Values.initContainer).caBundle).enabled }}
        {{- include "helm-framework.job.caBundleInit" . | trim | nindent 8 }}
        {{- end }}
        {{- if $drivers }}
        - name: install-drivers
          {{- with .Values.securityContext }}
          securityContext:
            {{- toYaml . | nindent 12 }}
          {{- end }}
          image: {{ include "helm-framework.liquibase.image" . | quote }}
          imagePullPolicy: {{ ($lb.image).pullPolicy | default "IfNotPresent" }}
          # lpm writes its package list to the working directory.
          workingDir: /liquibase/lib
          command:
            - lpm
          args:
            - add
            {{- range splitList " " $drivers }}
            - {{ . | quote }}
            {{- end }}
            - --global
            - --skip-existing
          {{- with $lb.extraEnvVars }}
          env:
            {{- tpl (toYaml .) $ | nindent 12 }}
          {{- end }}
          {{- with $lb.extraEnvFrom }}
          envFrom:
            {{- tpl (toYaml .) $ | nindent 12 }}
          {{- end }}
          {{- include "helm-framework.job.resources" (dict "root" . "resources" $res) | trim | nindent 10 }}
          volumeMounts:
            - name: liquibase-lib
              mountPath: /liquibase/lib
            {{- with (include "helm-framework.job.commonVolumeMounts" . | trim) }}
            {{- . | nindent 12 }}
            {{- end }}
        {{- end }}
      {{- end }}
      containers:
        - name: liquibase
          {{- with .Values.securityContext }}
          securityContext:
            {{- toYaml . | nindent 12 }}
          {{- end }}
          image: {{ include "helm-framework.liquibase.image" . | quote }}
          imagePullPolicy: {{ ($lb.image).pullPolicy | default "IfNotPresent" }}
          {{- with $command }}
          command:
            {{- toYaml . | nindent 12 }}
          {{- end }}
          {{- with $args }}
          args:
            {{- toYaml . | nindent 12 }}
          {{- end }}
          env:
            {{- include "helm-framework.liquibase.env" . | trim | nindent 12 }}
          {{- with $lb.extraEnvFrom }}
          envFrom:
            {{- tpl (toYaml .) $ | nindent 12 }}
          {{- end }}
          {{- include "helm-framework.job.resources" (dict "root" . "resources" $res) | trim | nindent 10 }}
          volumeMounts:
            {{- if $drivers }}
            - name: liquibase-lib
              mountPath: /liquibase/lib
              readOnly: true
            {{- end }}
            - name: liquibase-changelog
              mountPath: {{ $changelogMount | quote }}
              subPath: {{ $changelogKey | quote }}
              readOnly: true
            {{- if $hasMigrations }}
            - name: liquibase-migrations
              mountPath: {{ ($lb.migrations).mountPath | default "/liquibase/migrations" | quote }}
              subPath: migrations
              readOnly: true
            {{- end }}
            {{- with (include "helm-framework.job.commonVolumeMounts" . | trim) }}
            {{- . | nindent 12 }}
            {{- end }}
            {{- with $lb.volumeMounts }}
            {{- tpl (toYaml .) $ | nindent 12 }}
            {{- end }}
      volumes:
        {{- if $drivers }}
        - name: liquibase-lib
          emptyDir: {}
        {{- end }}
        - name: liquibase-changelog
          configMap:
            name: {{ include "helm-framework.liquibase.changelog-configmap-name" . }}
            items:
              - key: {{ $changelogKey | quote }}
                path: {{ $changelogKey | quote }}
        {{- if $hasMigrations }}
        - name: liquibase-migrations
          configMap:
            name: {{ include "helm-framework.liquibase.migrations-configmap-name" . }}
            # The files go into a subdirectory that is mounted by subPath: the
            # root of a ConfigMap volume also holds `..data` and a timestamped
            # directory, where `includeAll` finds every migration again.
            items:
              {{- range splitList " " (include "helm-framework.liquibase.migration-names" .) }}
              - key: {{ . | quote }}
                path: {{ printf "migrations/%s" . | quote }}
              {{- end }}
        {{- end }}
        {{- with (include "helm-framework.job.commonVolumes" . | trim) }}
        {{- . | nindent 8 }}
        {{- end }}
        {{- with $lb.volumes }}
        {{- tpl (toYaml .) $ | nindent 8 }}
        {{- end }}
      {{- with (include "helm-framework.job.scheduling" . | trim) }}
      {{- . | nindent 6 }}
      {{- end }}
{{- end }}
{{- end }}
