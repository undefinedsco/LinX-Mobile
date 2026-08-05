import React from 'react';
import {
  ActivityIndicator,
  KeyboardAvoidingView,
  Modal,
  Platform,
  Pressable,
  StyleSheet,
  Text,
  TextInput,
  useColorScheme,
  View,
} from 'react-native';
import { filesCopy, type FilesCreateKind } from '../copy';
import type { FilesSort } from '../domain/types';
import { LinxPalette, linxColors } from '../../ui/LinxPalette';
import type {FilesSourceIngestKind} from '../contract';

interface SheetShellProps {
  children: React.ReactNode;
  title: string;
  visible: boolean;
  onClose(): void;
}

export function SheetShell({
  children,
  title,
  visible,
  onClose,
}: SheetShellProps) {
  const isDark = useColorScheme() === 'dark';
  const colors = linxColors(isDark);
  return (
    <Modal
      animationType="slide"
      onRequestClose={onClose}
      presentationStyle="overFullScreen"
      transparent
      visible={visible}>
      <KeyboardAvoidingView
        behavior={Platform.OS === 'ios' ? 'padding' : undefined}
        style={styles.overlay}>
        <Pressable
          accessibilityLabel={filesCopy.close}
          accessibilityRole="button"
          onPress={onClose}
          style={styles.backdrop}
        />
        <View
          accessibilityViewIsModal
          style={[
            styles.sheet,
            {
              backgroundColor: colors.backgroundAlt,
              borderColor: colors.border,
            },
          ]}>
          <View style={[styles.handle, { backgroundColor: colors.border }]} />
          <View style={styles.sheetHeader}>
            <Text style={[styles.sheetTitle, { color: colors.text }]}>
              {title}
            </Text>
            <Pressable
              accessibilityLabel={filesCopy.close}
              accessibilityRole="button"
              hitSlop={10}
              onPress={onClose}>
              <Text style={[styles.closeText, { color: LinxPalette.accent }]}>
                {filesCopy.close}
              </Text>
            </Pressable>
          </View>
          {children}
        </View>
      </KeyboardAvoidingView>
    </Modal>
  );
}

function ActionRow({
  label,
  detail,
  destructive = false,
  disabled = false,
  onPress,
}: {
  label: string;
  detail?: string;
  destructive?: boolean;
  disabled?: boolean;
  onPress(): void;
}) {
  const isDark = useColorScheme() === 'dark';
  const colors = linxColors(isDark);
  return (
    <Pressable
      accessibilityRole="button"
      disabled={disabled}
      onPress={onPress}
      style={({ pressed }) => [
        styles.actionRow,
        {
          backgroundColor: pressed ? colors.selected : 'transparent',
          borderBottomColor: colors.border,
          opacity: disabled ? 0.45 : 1,
        },
      ]}>
      <Text
        style={[
          styles.actionLabel,
          { color: destructive ? LinxPalette.warning : colors.text },
        ]}>
        {label}
      </Text>
      {detail ? (
        <Text style={[styles.actionDetail, { color: colors.secondaryText }]}>
          {detail}
        </Text>
      ) : null}
    </Pressable>
  );
}

export function AddFilesSheet({
  visible,
  onClose,
  onChoose,
  onUpload,
  onUploadFolder,
  onAddWeb,
}: {
  visible: boolean;
  onClose(): void;
  onChoose(kind: FilesCreateKind): void;
  onUpload(): void;
  onUploadFolder?(): void;
  onAddWeb?(): void;
}) {
  return (
    <SheetShell onClose={onClose} title={filesCopy.add} visible={visible}>
      <ActionRow
        label={filesCopy.newFolder}
        onPress={() => onChoose('folder')}
      />
      <ActionRow
        label={filesCopy.newMarkdown}
        onPress={() => onChoose('markdown')}
      />
      <ActionRow
        label={filesCopy.newText}
        onPress={() => onChoose('text')}
      />
      <ActionRow
        label={filesCopy.newJSON}
        onPress={() => onChoose('json')}
      />
      <ActionRow label={filesCopy.uploadFiles} onPress={onUpload} />
      {onUploadFolder ? (
        <ActionRow label={filesCopy.uploadFolder} onPress={onUploadFolder} />
      ) : null}
      {onAddWeb ? (
        <ActionRow label="Add Web Source" detail="Approval required" onPress={onAddWeb} />
      ) : null}
    </SheetShell>
  );
}

export function AddWebSourceSheet({
  sourceUri,
  title,
  sourceKind,
  busy,
  error,
  visible,
  onChangeSourceUri,
  onChangeTitle,
  onChangeSourceKind,
  onClose,
  onSubmit,
}: {
  sourceUri: string;
  title: string;
  sourceKind: FilesSourceIngestKind;
  busy: boolean;
  error?: string;
  visible: boolean;
  onChangeSourceUri(value: string): void;
  onChangeTitle(value: string): void;
  onChangeSourceKind(value: FilesSourceIngestKind): void;
  onClose(): void;
  onSubmit(): void;
}) {
  const isDark = useColorScheme() === 'dark';
  const colors = linxColors(isDark);
  const valid = /^https?:\/\/[^\s]+$/i.test(sourceUri.trim()) && title.trim().length > 0;
  const kinds: Array<{value: FilesSourceIngestKind; label: string}> = [
    {value: 'url', label: 'Web'},
    {value: 'pdf', label: 'PDF'},
    {value: 'doc', label: 'Word'},
    {value: 'ppt', label: 'PPT'},
  ];
  return (
    <SheetShell onClose={busy ? () => undefined : onClose} title="Add Web Source" visible={visible}>
      <View style={styles.form}>
        <Text style={[styles.fieldLabel, {color: colors.secondaryText}]}>Source URL</Text>
        <TextInput
          accessibilityLabel="Source URL"
          autoCapitalize="none"
          autoCorrect={false}
          editable={!busy}
          keyboardType="url"
          onChangeText={onChangeSourceUri}
          placeholder="https://example.com/article"
          placeholderTextColor={colors.secondaryText}
          style={[styles.textInput, {backgroundColor: colors.input, borderColor: colors.border, color: colors.text}]}
          value={sourceUri}
        />
        <Text style={[styles.fieldLabel, {color: colors.secondaryText}]}>Card title</Text>
        <TextInput
          accessibilityLabel="Card title"
          editable={!busy}
          onChangeText={onChangeTitle}
          placeholder="Quarterly report"
          placeholderTextColor={colors.secondaryText}
          style={[styles.textInput, {backgroundColor: colors.input, borderColor: colors.border, color: colors.text}]}
          value={title}
        />
        <View style={styles.kindRow}>
          {kinds.map(kind => (
            <Pressable
              accessibilityRole="button"
              key={kind.value}
              onPress={() => onChangeSourceKind(kind.value)}
              style={[
                styles.kindButton,
                {borderColor: colors.border},
                sourceKind === kind.value ? {backgroundColor: LinxPalette.accent} : null,
              ]}>
              <Text style={[{color: colors.text}, sourceKind === kind.value && styles.selectedText]}>{kind.label}</Text>
            </Pressable>
          ))}
        </View>
        <Text style={[styles.sourceHelp, {color: colors.secondaryText}]}>
          {sourceKind === 'url'
            ? 'Fetched without Pod credentials and converted to at most 12,000 Markdown characters.'
            : sourceKind === 'pdf'
              ? 'Uses a native extraction adapter when available; image-only PDFs are not OCRed.'
              : 'Uses an extraction adapter when available, otherwise creates progressive Ingest ranges.'}
        </Text>
        {error ? <Text accessibilityRole="alert" style={{color: LinxPalette.warning}}>{error}</Text> : null}
        <Pressable
          accessibilityRole="button"
          disabled={!valid || busy}
          onPress={onSubmit}
          style={[styles.submitButton, !valid || busy ? styles.submitButtonDisabled : null]}>
          {busy ? <ActivityIndicator color="#fff" /> : <Text style={styles.submitButtonText}>Add for approval</Text>}
        </Pressable>
      </View>
    </SheetShell>
  );
}

export function ItemActionsSheet({
  itemName,
  visible,
  onClose,
  onRename,
  onCopy,
  onMove,
  onInspect,
  onDelete,
}: {
  itemName: string;
  visible: boolean;
  onClose(): void;
  onRename(): void;
  onCopy(): void;
  onMove(): void;
  onInspect?(): void;
  onDelete(): void;
}) {
  return (
    <SheetShell onClose={onClose} title={itemName} visible={visible}>
      <ActionRow label={filesCopy.rename} onPress={onRename} />
      <ActionRow label={filesCopy.copy} onPress={onCopy} />
      <ActionRow label={filesCopy.move} onPress={onMove} />
      {onInspect ? (
        <ActionRow label="Metadata & Access" detail=".meta / ACL / ACR" onPress={onInspect} />
      ) : null}
      <ActionRow destructive label={filesCopy.delete} onPress={onDelete} />
    </SheetShell>
  );
}

export function NamePromptSheet({
  title,
  label,
  value,
  busy,
  visible,
  actionLabel,
  onChangeText,
  onClose,
  onSubmit,
}: {
  title: string;
  label: string;
  value: string;
  busy: boolean;
  visible: boolean;
  actionLabel: string;
  onChangeText(value: string): void;
  onClose(): void;
  onSubmit(): void;
}) {
  const isDark = useColorScheme() === 'dark';
  const colors = linxColors(isDark);
  const canSubmit = value.trim().length > 0 && !busy;
  return (
    <SheetShell onClose={onClose} title={title} visible={visible}>
      <View style={styles.form}>
        <Text style={[styles.fieldLabel, { color: colors.secondaryText }]}>
          {label}
        </Text>
        <TextInput
          accessibilityLabel={label}
          autoCapitalize="none"
          autoCorrect={false}
          autoFocus
          editable={!busy}
          onChangeText={onChangeText}
          onSubmitEditing={canSubmit ? onSubmit : undefined}
          returnKeyType="done"
          selectTextOnFocus
          style={[
            styles.textInput,
            {
              backgroundColor: colors.input,
              borderColor: colors.border,
              color: colors.text,
            },
          ]}
          testID="files-name-input"
          value={value}
        />
        <Pressable
          accessibilityRole="button"
          disabled={!canSubmit}
          onPress={onSubmit}
          style={[
            styles.submitButton,
            canSubmit ? null : styles.submitButtonDisabled,
          ]}
          testID="files-name-submit">
          {busy ? (
            <ActivityIndicator color="#ffffff" />
          ) : (
            <Text style={styles.submitButtonText}>{actionLabel}</Text>
          )}
        </Pressable>
      </View>
    </SheetShell>
  );
}

const SORT_FIELDS: Array<{ field: FilesSort['field']; label: string }> = [
  { field: 'name', label: filesCopy.sortName },
  { field: 'type', label: filesCopy.sortType },
  { field: 'size', label: filesCopy.sortSize },
  { field: 'modifiedAt' as FilesSort['field'], label: filesCopy.sortModified },
];

export function SortSheet({
  sort,
  visible,
  onChange,
  onClose,
}: {
  sort: FilesSort;
  visible: boolean;
  onChange(sort: FilesSort): void;
  onClose(): void;
}) {
  return (
    <SheetShell onClose={onClose} title={filesCopy.sortBy} visible={visible}>
      {SORT_FIELDS.map(option => (
        <ActionRow
          detail={
            sort.field === option.field ? filesCopy.selected : undefined
          }
          key={String(option.field)}
          label={option.label}
          onPress={() => onChange({ ...sort, field: option.field })}
        />
      ))}
      <ActionRow
        detail={
          sort.direction === 'ascending' ? filesCopy.selected : undefined
        }
        label={filesCopy.ascending}
        onPress={() => onChange({ ...sort, direction: 'ascending' })}
      />
      <ActionRow
        detail={
          sort.direction === 'descending' ? filesCopy.selected : undefined
        }
        label={filesCopy.descending}
        onPress={() => onChange({ ...sort, direction: 'descending' })}
      />
    </SheetShell>
  );
}

const styles = StyleSheet.create({
  overlay: {
    flex: 1,
    justifyContent: 'flex-end',
  },
  backdrop: {
    backgroundColor: 'rgba(0, 0, 0, 0.32)',
    ...StyleSheet.absoluteFill,
  },
  sheet: {
    borderTopLeftRadius: 16,
    borderTopRightRadius: 16,
    borderWidth: StyleSheet.hairlineWidth,
    maxHeight: '88%',
    paddingBottom: Platform.OS === 'ios' ? 28 : 16,
  },
  handle: {
    alignSelf: 'center',
    borderRadius: 2,
    height: 4,
    marginTop: 8,
    width: 36,
  },
  sheetHeader: {
    alignItems: 'center',
    flexDirection: 'row',
    justifyContent: 'space-between',
    minHeight: 52,
    paddingHorizontal: 16,
  },
  kindRow: {
    flexDirection: 'row',
    gap: 8,
  },
  kindButton: {
    borderRadius: 8,
    borderWidth: StyleSheet.hairlineWidth,
    paddingHorizontal: 12,
    paddingVertical: 8,
  },
  sourceHelp: {
    fontSize: 13,
    lineHeight: 18,
  },
  sheetTitle: {
    flex: 1,
    fontSize: 17,
    fontWeight: '600',
    marginRight: 16,
  },
  closeText: {
    fontSize: 14,
    fontWeight: '600',
  },
  actionRow: {
    borderBottomWidth: StyleSheet.hairlineWidth,
    flexDirection: 'row',
    justifyContent: 'space-between',
    minHeight: 50,
    paddingHorizontal: 16,
    paddingVertical: 14,
  },
  actionLabel: {
    fontSize: 15,
    fontWeight: '500',
  },
  actionDetail: {
    fontSize: 13,
  },
  form: {
    gap: 9,
    paddingHorizontal: 16,
    paddingVertical: 8,
  },
  fieldLabel: {
    fontSize: 13,
    fontWeight: '500',
  },
  textInput: {
    borderRadius: 8,
    borderWidth: StyleSheet.hairlineWidth,
    fontSize: 16,
    minHeight: 44,
    paddingHorizontal: 12,
    paddingVertical: 10,
  },
  submitButton: {
    alignItems: 'center',
    backgroundColor: LinxPalette.accent,
    borderRadius: 8,
    justifyContent: 'center',
    marginTop: 5,
    minHeight: 44,
  },
  submitButtonDisabled: {
    opacity: 0.45,
  },
  submitButtonText: {
    color: '#ffffff',
    fontSize: 15,
    fontWeight: '600',
  },
  selectedText: {
    color: '#ffffff',
  },
});
