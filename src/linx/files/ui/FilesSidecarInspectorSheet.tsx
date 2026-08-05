import React, {useEffect, useMemo, useState} from 'react';
import {
  ActivityIndicator,
  Modal,
  Pressable,
  ScrollView,
  StyleSheet,
  Text,
  TextInput,
  useColorScheme,
  View,
} from 'react-native';
import {SafeAreaView} from 'react-native-safe-area-context';
import {
  projectFilesStructuredResource,
  type FilesRdfTerm,
} from '../contract';
import type {PodFileEntry} from '../domain';
import {
  filesAccessModes,
  type FilesAccessAudience,
  type FilesAccessRole,
  type FilesSidecarDocument,
  type FilesSidecarExistence,
  type FilesSidecarSnapshot,
  type SidecarService,
} from '../data/SidecarService';
import {LinxPalette, linxColors} from '../../ui/LinxPalette';

const AUDIENCES: Array<{value: FilesAccessAudience; label: string}> = [
  {value: 'public', label: 'Public'},
  {value: 'authenticated', label: 'Signed-in'},
  {value: 'agent', label: 'Agent / WebID'},
];

const ROLES: Array<{value: FilesAccessRole; label: string}> = [
  {value: 'viewer', label: 'Viewer'},
  {value: 'contributor', label: 'Contributor'},
  {value: 'editor', label: 'Editor'},
  {value: 'manager', label: 'Manager'},
];

export function FilesSidecarInspectorSheet({
  entry,
  service,
  visible,
  onClose,
  onStaged,
}: {
  entry: PodFileEntry | undefined;
  service: SidecarService;
  visible: boolean;
  onClose(): void;
  onStaged(): void;
}) {
  const isDark = useColorScheme() === 'dark';
  const colors = linxColors(isDark);
  const [snapshot, setSnapshot] = useState<FilesSidecarSnapshot>();
  const [loading, setLoading] = useState(false);
  const [submitting, setSubmitting] = useState(false);
  const [error, setError] = useState<string>();
  const [audience, setAudience] = useState<FilesAccessAudience>('agent');
  const [role, setRole] = useState<FilesAccessRole>('viewer');
  const [agentWebId, setAgentWebId] = useState('');
  const [reason, setReason] = useState('');
  const [showRawMeta, setShowRawMeta] = useState(false);
  const [showRawAccess, setShowRawAccess] = useState(false);

  useEffect(() => {
    if (!visible || !entry) return;
    const controller = new AbortController();
    setLoading(true);
    setSnapshot(undefined);
    setError(undefined);
    service.load(entry, controller.signal).then(value => {
      if (!controller.signal.aborted) setSnapshot(value);
    }).catch(value => {
      if (!controller.signal.aborted) {
        setError(value instanceof Error ? value.message : String(value));
      }
    }).finally(() => {
      if (!controller.signal.aborted) setLoading(false);
    });
    return () => controller.abort();
  }, [entry, service, visible]);

  const metadata = useMemo(() => {
    if (!snapshot?.actualMeta.content) return [];
    const projection = projectFilesStructuredResource({
      documentUri: snapshot.actualMeta.uri,
      source: snapshot.actualMeta.content,
      mimeType: snapshot.actualMeta.mimeType,
    });
    return projection.rows.flatMap(row => row.cells)
      .filter(cell => isUserMetadataPredicate(cell.predicate.value))
      .slice(0, 12)
      .map(cell => ({
        predicate: shortName(cell.predicate.value),
        value: cell.values.map(termLabel).join(', '),
      }));
  }, [snapshot]);

  const activeDocument = resolveActiveDocument(snapshot);
  const invalidAgent = audience === 'agent' && !isHttpUri(agentWebId.trim());

  const submit = async () => {
    if (!snapshot || submitting || invalidAgent) return;
    setSubmitting(true);
    setError(undefined);
    try {
      await service.stageAccessRequest(snapshot, {
        audience,
        role,
        agentWebId,
        reason,
      });
      onStaged();
      onClose();
    } catch (value) {
      setError(value instanceof Error ? value.message : String(value));
    } finally {
      setSubmitting(false);
    }
  };

  return (
    <Modal
      animationType="slide"
      onRequestClose={submitting ? () => undefined : onClose}
      presentationStyle="pageSheet"
      visible={visible}>
      <SafeAreaView style={[styles.container, {backgroundColor: colors.background}]}>
        <View style={[styles.header, {borderBottomColor: colors.border}]}>
          <Text numberOfLines={1} style={[styles.title, {color: colors.text}]}>Resource Inspector</Text>
          <Pressable accessibilityRole="button" disabled={submitting} onPress={onClose}>
            <Text style={[styles.done, {color: LinxPalette.accent}]}>Done</Text>
          </Pressable>
        </View>
        {loading && !snapshot ? (
          <View style={styles.center}>
            <ActivityIndicator color={LinxPalette.accent} />
            <Text style={{color: colors.secondaryText}}>Loading sidecars…</Text>
          </View>
        ) : snapshot ? (
          <ScrollView contentContainerStyle={styles.content} keyboardShouldPersistTaps="handled">
            <Section title="Owner" colors={colors}>
              <KeyValue label="Resource" value={snapshot.ownerUri} colors={colors} />
              {snapshot.wacAllow ? <KeyValue label="WAC-Allow" value={snapshot.wacAllow} colors={colors} /> : null}
            </Section>

            <Section title="Metadata (.meta)" colors={colors}>
              <DocumentRow label="Actual source" document={snapshot.actualMeta} colors={colors} />
              {metadata.map((item, index) => (
                <KeyValue key={`${item.predicate}-${index}`} label={item.predicate} value={item.value} colors={colors} />
              ))}
              {snapshot.actualMeta.content ? (
                <Disclosure
                  colors={colors}
                  expanded={showRawMeta}
                  label="Raw metadata"
                  onPress={() => setShowRawMeta(value => !value)}
                  source={snapshot.actualMeta.content}
                />
              ) : null}
            </Section>

            <Section title="Access Provider & Source" colors={colors}>
              {snapshot.activeAccessSource ? (
                <>
                  <KeyValue label="Active provider" value={snapshot.activeAccessSource.provider.toUpperCase()} colors={colors} />
                  <KeyValue
                    label="Inheritance"
                    value={snapshot.activeAccessSource.inheritance === 'direct' ? 'Direct' : 'Inherited / candidate'}
                    colors={colors}
                  />
                  <KeyValue label="Policy" value={snapshot.activeAccessSource.uri} colors={colors} />
                </>
              ) : (
                <Text style={{color: colors.secondaryText}}>The Pod did not link an active ACL/ACR source.</Text>
              )}
              <DocumentRow label="ACL candidate" document={snapshot.acl} colors={colors} />
              <DocumentRow label="ACR candidate" document={snapshot.acr} colors={colors} />
              {activeDocument?.content ? (
                <Disclosure
                  colors={colors}
                  expanded={showRawAccess}
                  label="Raw policy source"
                  onPress={() => setShowRawAccess(value => !value)}
                  source={activeDocument.content}
                />
              ) : null}
            </Section>

            <Section title="Request Access Change" colors={colors}>
              <ChoiceRow<FilesAccessAudience>
                colors={colors}
                options={AUDIENCES}
                selected={audience}
                onChange={setAudience}
              />
              {audience === 'agent' ? (
                <TextInput
                  accessibilityLabel="Agent WebID"
                  autoCapitalize="none"
                  autoCorrect={false}
                  keyboardType="url"
                  onChangeText={setAgentWebId}
                  placeholder="https://agent.example/profile#me"
                  placeholderTextColor={colors.tertiaryText}
                  style={[styles.input, {backgroundColor: colors.input, borderColor: colors.border, color: colors.text}]}
                  value={agentWebId}
                />
              ) : null}
              <ChoiceRow<FilesAccessRole>
                colors={colors}
                options={ROLES}
                selected={role}
                onChange={setRole}
              />
              <Text style={[styles.help, {color: colors.secondaryText}]}>Modes: {filesAccessModes(role).join(', ')}</Text>
              <TextInput
                accessibilityLabel="Access request reason"
                multiline
                onChangeText={setReason}
                placeholder="Reason"
                placeholderTextColor={colors.tertiaryText}
                style={[styles.input, styles.reasonInput, {backgroundColor: colors.input, borderColor: colors.border, color: colors.text}]}
                value={reason}
              />
              {service.targetProvider(snapshot) === 'acr' ? (
                <Text style={[styles.warning, {color: LinxPalette.warning}]}>
                  ACR/ACP requests are recorded for review only and are never shown as automatically applied.
                </Text>
              ) : null}
              <Text style={[styles.help, {color: colors.secondaryText}]}>
                This creates an immutable Access proposal. Canonical policy changes only after explicit approval.
              </Text>
              {error ? <Text accessibilityRole="alert" style={{color: LinxPalette.warning}}>{error}</Text> : null}
              <Pressable
                accessibilityRole="button"
                disabled={submitting || invalidAgent}
                onPress={submit}
                style={[styles.submit, submitting || invalidAgent ? styles.disabled : null]}>
                {submitting ? <ActivityIndicator color="#fff" /> : <Text style={styles.submitText}>Create Access Request</Text>}
              </Pressable>
            </Section>
          </ScrollView>
        ) : (
          <View style={styles.center}>
            <Text accessibilityRole="alert" style={{color: colors.text}}>Sidecars unavailable</Text>
            <Text style={{color: colors.secondaryText}}>{error ?? 'The Pod did not expose sidecar information.'}</Text>
          </View>
        )}
      </SafeAreaView>
    </Modal>
  );
}

type Colors = ReturnType<typeof linxColors>;

function Section({
  title,
  colors,
  children,
}: {
  title: string;
  colors: Colors;
  children: React.ReactNode;
}) {
  return (
    <View style={[styles.section, {backgroundColor: colors.surface, borderColor: colors.border}]}>
      <Text style={[styles.sectionTitle, {color: colors.secondaryText}]}>{title}</Text>
      {children}
    </View>
  );
}

function KeyValue({label, value, colors}: {label: string; value: string; colors: Colors}) {
  return (
    <View style={[styles.keyValue, {borderTopColor: colors.border}]}>
      <Text style={[styles.key, {color: colors.text}]}>{label}</Text>
      <Text selectable style={[styles.value, {color: colors.secondaryText}]}>{value}</Text>
    </View>
  );
}

function DocumentRow({
  label,
  document,
  colors,
}: {
  label: string;
  document: FilesSidecarDocument;
  colors: Colors;
}) {
  return (
    <View style={[styles.document, {borderTopColor: colors.border}]}>
      <View style={styles.documentHeader}>
        <Text style={{color: colors.text}}>{label}</Text>
        <Text style={{color: existenceColor(document.existence)}}>{existenceLabel(document.existence)}</Text>
      </View>
      <Text selectable style={[styles.uri, {color: colors.secondaryText}]}>{document.uri}</Text>
    </View>
  );
}

function Disclosure({
  label,
  source,
  expanded,
  colors,
  onPress,
}: {
  label: string;
  source: string;
  expanded: boolean;
  colors: Colors;
  onPress(): void;
}) {
  return (
    <View style={[styles.disclosure, {borderTopColor: colors.border}]}>
      <Pressable accessibilityRole="button" onPress={onPress}>
        <Text style={{color: LinxPalette.accent}}>{expanded ? 'Hide' : 'Show'} {label.toLowerCase()}</Text>
      </Pressable>
      {expanded ? <Text selectable style={[styles.raw, {color: colors.secondaryText}]}>{source}</Text> : null}
    </View>
  );
}

function ChoiceRow<Value extends string>({
  options,
  selected,
  colors,
  onChange,
}: {
  options: Array<{value: Value; label: string}>;
  selected: Value;
  colors: Colors;
  onChange(value: Value): void;
}) {
  return (
    <View style={styles.choices}>
      {options.map(option => (
        <Pressable
          accessibilityRole="button"
          key={option.value}
          onPress={() => onChange(option.value)}
          style={[
            styles.choice,
            {borderColor: colors.border},
            selected === option.value ? {backgroundColor: LinxPalette.accent} : null,
          ]}>
          <Text style={[{color: colors.text}, selected === option.value && styles.selectedText]}>{option.label}</Text>
        </Pressable>
      ))}
    </View>
  );
}

function existenceLabel(value: FilesSidecarExistence): string {
  if (value.kind === 'exists') return 'Available';
  if (value.kind === 'missing') return 'Missing';
  if (value.kind === 'inaccessible') return `Inaccessible (${value.status})`;
  return `HTTP ${value.status}`;
}

function resolveActiveDocument(
  snapshot: FilesSidecarSnapshot | undefined,
): FilesSidecarDocument | undefined {
  if (!snapshot?.activeAccessSource) return undefined;
  if (snapshot.activeAccessSource.uri === snapshot.acl.uri) return snapshot.acl;
  if (snapshot.activeAccessSource.uri === snapshot.acr.uri) return snapshot.acr;
  return undefined;
}

function existenceColor(value: FilesSidecarExistence): string {
  if (value.kind === 'exists') return LinxPalette.accent;
  if (value.kind === 'missing') return '#7b8581';
  return LinxPalette.warning;
}

function isUserMetadataPredicate(value: string): boolean {
  const normalized = value.toLowerCase();
  return normalized !== 'http://www.w3.org/1999/02/22-rdf-syntax-ns#type' &&
    !normalized.includes('w3id.org/solid/acp') &&
    !/(?:#|\/)(?:modified|mtime|size|format|preferrednamespaceprefix)$/.test(normalized);
}

function shortName(value: string): string {
  return value.split(/[#/]/).filter(Boolean).at(-1) ?? value;
}

function termLabel(value: FilesRdfTerm): string {
  return value.value;
}

function isHttpUri(value: string): boolean {
  try {
    const uri = new URL(value);
    return uri.protocol === 'https:' || uri.protocol === 'http:';
  } catch {
    return false;
  }
}

const styles = StyleSheet.create({
  container: {flex: 1},
  header: {
    alignItems: 'center',
    borderBottomWidth: StyleSheet.hairlineWidth,
    flexDirection: 'row',
    minHeight: 52,
    paddingHorizontal: 16,
  },
  title: {flex: 1, fontSize: 17, fontWeight: '600'},
  done: {fontSize: 15, fontWeight: '600'},
  center: {alignItems: 'center', flex: 1, gap: 12, justifyContent: 'center', padding: 24},
  content: {gap: 14, padding: 16, paddingBottom: 36},
  section: {borderRadius: 12, borderWidth: StyleSheet.hairlineWidth, overflow: 'hidden', paddingBottom: 8},
  sectionTitle: {fontSize: 12, fontWeight: '700', letterSpacing: 0.5, paddingHorizontal: 14, paddingVertical: 11, textTransform: 'uppercase'},
  keyValue: {borderTopWidth: StyleSheet.hairlineWidth, flexDirection: 'row', gap: 12, paddingHorizontal: 14, paddingVertical: 11},
  key: {fontSize: 14, fontWeight: '500', width: 104},
  value: {flex: 1, fontSize: 13, textAlign: 'right'},
  document: {borderTopWidth: StyleSheet.hairlineWidth, gap: 5, paddingHorizontal: 14, paddingVertical: 11},
  documentHeader: {flexDirection: 'row', justifyContent: 'space-between'},
  uri: {fontSize: 12},
  disclosure: {borderTopWidth: StyleSheet.hairlineWidth, gap: 9, paddingHorizontal: 14, paddingVertical: 11},
  raw: {fontFamily: 'monospace', fontSize: 11, lineHeight: 16},
  choices: {flexDirection: 'row', flexWrap: 'wrap', gap: 8, paddingHorizontal: 14, paddingVertical: 8},
  choice: {borderRadius: 8, borderWidth: StyleSheet.hairlineWidth, paddingHorizontal: 11, paddingVertical: 8},
  input: {borderRadius: 8, borderWidth: StyleSheet.hairlineWidth, marginHorizontal: 14, marginVertical: 6, minHeight: 44, paddingHorizontal: 11, paddingVertical: 9},
  reasonInput: {minHeight: 72, textAlignVertical: 'top'},
  help: {fontSize: 12, lineHeight: 17, paddingHorizontal: 14, paddingVertical: 4},
  warning: {fontSize: 12, lineHeight: 17, paddingHorizontal: 14, paddingVertical: 5},
  submit: {alignItems: 'center', backgroundColor: LinxPalette.accent, borderRadius: 8, justifyContent: 'center', margin: 14, minHeight: 44},
  submitText: {color: '#fff', fontSize: 15, fontWeight: '600'},
  selectedText: {color: '#fff'},
  disabled: {opacity: 0.45},
});
