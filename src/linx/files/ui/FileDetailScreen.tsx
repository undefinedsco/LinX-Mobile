import React, {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
} from 'react';
import {
  ActivityIndicator,
  Pressable,
  ScrollView,
  StyleSheet,
  Text,
  useColorScheme,
  View,
} from 'react-native';
import { filesCopy } from '../copy';
import { isEditableContent } from '../domain';
import type { PodFileEntry, PodTextDocument } from '../domain/types';
import type { FilesExperienceState } from '../state/useFilesExperience';
import { LinxPalette, linxColors } from '../../ui/LinxPalette';
import {
  documentContents,
  documentIsReadOnly,
  entryModifiedAt,
  entrySize,
  fileKindMark,
  fileTypeLabel,
  formatFileSize,
  formatModifiedAt,
  isReadOnlyRdfEntry,
  isTextEntry,
} from './filePresentation';

export interface FileDetailScreenProps {
  experience: FilesExperienceState;
  entry: PodFileEntry;
  onBack(): void;
  onEdit(entry: PodFileEntry): void;
  onPreview(entry: PodFileEntry, localUri: string): void | Promise<void>;
  onExport(entry: PodFileEntry, localUri: string): void | Promise<void>;
}

export interface FileDetailViewProps {
  entry: PodFileEntry;
  document?: PodTextDocument;
  isDark: boolean;
  loading: boolean;
  transferring: 'preview' | 'export' | null;
  canEdit: boolean;
  errorMessage?: string;
  onBack(): void;
  onRetry(): void;
  onEdit(): void;
  onPreview(): void;
  onExport(): void;
}

function DetailRow({
  isDark,
  label,
  value,
}: {
  isDark: boolean;
  label: string;
  value: string;
}) {
  const colors = linxColors(isDark);
  return (
    <View style={[styles.detailRow, { borderBottomColor: colors.border }]}>
      <Text style={[styles.detailLabel, { color: colors.secondaryText }]}>
        {label}
      </Text>
      <Text
        numberOfLines={2}
        selectable
        style={[styles.detailValue, { color: colors.text }]}>
        {value}
      </Text>
    </View>
  );
}

function ActionButton({
  isDark,
  label,
  loading,
  primary = false,
  onPress,
}: {
  isDark: boolean;
  label: string;
  loading?: boolean;
  primary?: boolean;
  onPress(): void;
}) {
  const colors = linxColors(isDark);
  return (
    <Pressable
      accessibilityRole="button"
      disabled={loading}
      onPress={onPress}
      style={({ pressed }) => [
        styles.actionButton,
        {
          backgroundColor: primary
            ? pressed
              ? LinxPalette.accentPressed
              : LinxPalette.accent
            : pressed
              ? colors.selected
              : colors.surface,
          borderColor: primary ? LinxPalette.accent : colors.border,
          opacity: loading ? 0.6 : 1,
        },
      ]}>
      {loading ? (
        <ActivityIndicator
          color={primary ? '#ffffff' : LinxPalette.accent}
          size="small"
        />
      ) : (
        <Text
          style={[
            styles.actionButtonText,
            primary ? styles.actionButtonTextPrimary : { color: colors.text },
          ]}>
          {label}
        </Text>
      )}
    </Pressable>
  );
}

export function FileDetailView({
  entry,
  document,
  isDark,
  loading,
  transferring,
  canEdit,
  errorMessage,
  onBack,
  onRetry,
  onEdit,
  onPreview,
  onExport,
}: FileDetailViewProps) {
  const colors = linxColors(isDark);
  const rawText = document ? documentContents(document) : undefined;
  const readOnlyRDF = isReadOnlyRdfEntry(entry);
  return (
    <View style={[styles.container, { backgroundColor: colors.background }]}>
      <View
        style={[
          styles.header,
          {
            backgroundColor: colors.backgroundAlt,
            borderBottomColor: colors.border,
          },
        ]}>
        <Pressable
          accessibilityRole="button"
          onPress={onBack}
          style={styles.headerButton}>
          <Text style={[styles.headerAction, { color: LinxPalette.accent }]}>
            {filesCopy.back}
          </Text>
        </Pressable>
        <Text
          numberOfLines={1}
          style={[styles.headerTitle, { color: colors.text }]}>
          {filesCopy.fileDetails}
        </Text>
        <View style={styles.headerButton} />
      </View>

      <ScrollView contentContainerStyle={styles.content}>
        <View style={styles.identity}>
          <View
            style={[
              styles.fileMark,
              {
                backgroundColor: colors.elevatedSurface,
                borderColor: colors.border,
              },
            ]}>
            <Text style={[styles.fileMarkText, { color: LinxPalette.accent }]}>
              {fileKindMark(entry)}
            </Text>
          </View>
          <Text selectable style={[styles.fileName, { color: colors.text }]}>
            {entry.name}
          </Text>
          <Text style={[styles.fileType, { color: colors.secondaryText }]}>
            {fileTypeLabel(entry)}
          </Text>
        </View>

        {errorMessage ? (
          <View
            style={[
              styles.errorPanel,
              isDark ? styles.errorPanelDark : styles.errorPanelLight,
              { borderColor: LinxPalette.warning },
            ]}>
            <Text accessibilityRole="alert" style={[styles.errorText, { color: colors.text }]}>
              {errorMessage}
            </Text>
            <Pressable accessibilityRole="button" onPress={onRetry}>
              <Text style={styles.retryText}>{filesCopy.retry}</Text>
            </Pressable>
          </View>
        ) : null}

        <View style={styles.actions}>
          {canEdit ? (
            <ActionButton
              isDark={isDark}
              label={filesCopy.edit}
              onPress={onEdit}
              primary
            />
          ) : (
            <ActionButton
              isDark={isDark}
              label={filesCopy.preview}
              loading={transferring === 'preview'}
              onPress={onPreview}
              primary
            />
          )}
          <ActionButton
            isDark={isDark}
            label={filesCopy.export}
            loading={transferring === 'export'}
            onPress={onExport}
          />
        </View>

        {readOnlyRDF ? (
          <View
            style={[
              styles.readOnlyNotice,
              {
                backgroundColor: colors.elevatedSurface,
                borderColor: colors.border,
              },
            ]}>
            <Text style={[styles.readOnlyText, { color: colors.secondaryText }]}>
              {filesCopy.readOnlyRDF}
            </Text>
          </View>
        ) : null}

        {loading ? (
          <View style={styles.previewLoading}>
            <ActivityIndicator color={LinxPalette.accent} />
            <Text style={[styles.loadingText, { color: colors.secondaryText }]}>
              {filesCopy.loadingFile}
            </Text>
          </View>
        ) : rawText !== undefined ? (
          <View
            style={[
              styles.previewPanel,
              {
                backgroundColor: colors.surface,
                borderColor: colors.border,
              },
            ]}>
            <Text style={[styles.previewHeading, { color: colors.text }]}>
              {filesCopy.preview}
            </Text>
            <Text
              selectable
              style={[styles.previewText, { color: colors.text }]}>
              {rawText || filesCopy.emptyFile}
            </Text>
          </View>
        ) : null}

        <View
          style={[
            styles.details,
            {
              backgroundColor: colors.surface,
              borderColor: colors.border,
            },
          ]}>
          <DetailRow
            isDark={isDark}
            label={filesCopy.typeLabel}
            value={fileTypeLabel(entry)}
          />
          <DetailRow
            isDark={isDark}
            label={filesCopy.sizeLabel}
            value={formatFileSize(entrySize(entry)) ?? filesCopy.unknown}
          />
          <DetailRow
            isDark={isDark}
            label={filesCopy.modifiedLabel}
            value={
              formatModifiedAt(entryModifiedAt(entry)) ?? filesCopy.unknown
            }
          />
          <DetailRow
            isDark={isDark}
            label={filesCopy.locationLabel}
            value={entry.url}
          />
        </View>
      </ScrollView>
    </View>
  );
}

export function FileDetailScreen({
  experience,
  entry,
  onBack,
  onEdit,
  onPreview,
  onExport,
}: FileDetailScreenProps) {
  const isDark = useColorScheme() === 'dark';
  const [document, setDocument] = useState<PodTextDocument>();
  const [loading, setLoading] = useState(false);
  const [transferring, setTransferring] = useState<
    'preview' | 'export' | null
  >(null);
  const [errorMessage, setErrorMessage] = useState<string>();
  const entryRef = useRef(entry);
  const loadGenerationRef = useRef(0);
  const readText = experience.readText;
  const downloadToCache = experience.downloadToCache;
  entryRef.current = entry;

  const shouldLoadText = isTextEntry(entry);
  const load = useCallback(async (requestedUrl: string, signal?: AbortSignal) => {
    if (!shouldLoadText) {
      return;
    }
    loadGenerationRef.current += 1;
    const generation = loadGenerationRef.current;
    setLoading(true);
    setErrorMessage(undefined);
    try {
      const loaded = await readText(entryRef.current, signal);
      if (
        !signal?.aborted &&
        generation === loadGenerationRef.current &&
        entryRef.current.url === requestedUrl
      ) {
        setDocument(loaded);
      }
    } catch (error) {
      if (!signal?.aborted && generation === loadGenerationRef.current) {
        setErrorMessage(error instanceof Error ? error.message : String(error));
      }
    } finally {
      if (!signal?.aborted && generation === loadGenerationRef.current) {
        setLoading(false);
      }
    }
  }, [readText, shouldLoadText]);

  useEffect(() => {
    const controller = new AbortController();
    load(entry.url, controller.signal).catch(() => undefined);
    return () => controller.abort();
  }, [entry.url, load]);

  const transfer = useCallback(
    async (
      mode: 'preview' | 'export',
      callback: (
        selectedEntry: PodFileEntry,
        localUri: string,
      ) => void | Promise<void>,
    ) => {
      setTransferring(mode);
      setErrorMessage(undefined);
      try {
        const currentEntry = entryRef.current;
        const localUri = await downloadToCache(currentEntry);
        await callback(currentEntry, localUri);
      } catch (error) {
        setErrorMessage(error instanceof Error ? error.message : String(error));
      } finally {
        setTransferring(null);
      }
    },
    [downloadToCache],
  );

  const canEdit = useMemo(
    () =>
      document
        ? !documentIsReadOnly(document)
        : isEditableContent({
            url: entry.url,
            mimeType: entry.metadata?.mimeType,
            byteCount: entry.metadata?.byteCount,
            isContainer: false,
          }),
    [document, entry],
  );

  return (
    <FileDetailView
      canEdit={canEdit}
      document={document}
      entry={entry}
      errorMessage={errorMessage}
      isDark={isDark}
      loading={loading}
      onBack={onBack}
      onEdit={() => onEdit(entry)}
      onExport={() => {
        transfer('export', onExport).catch(() => undefined);
      }}
      onPreview={() => {
        transfer('preview', onPreview).catch(() => undefined);
      }}
      onRetry={() => {
        load(entry.url).catch(() => undefined);
      }}
      transferring={transferring}
    />
  );
}

const styles = StyleSheet.create({
  container: {
    flex: 1,
  },
  header: {
    alignItems: 'center',
    borderBottomWidth: StyleSheet.hairlineWidth,
    flexDirection: 'row',
    minHeight: 58,
    paddingHorizontal: 8,
  },
  headerButton: {
    alignItems: 'center',
    justifyContent: 'center',
    minHeight: 44,
    minWidth: 64,
  },
  headerAction: {
    fontSize: 14,
    fontWeight: '600',
  },
  headerTitle: {
    flex: 1,
    fontSize: 16,
    fontWeight: '600',
    textAlign: 'center',
  },
  content: {
    gap: 18,
    padding: 16,
    paddingBottom: 40,
  },
  identity: {
    alignItems: 'center',
    paddingVertical: 12,
  },
  fileMark: {
    alignItems: 'center',
    borderRadius: 10,
    borderWidth: StyleSheet.hairlineWidth,
    height: 64,
    justifyContent: 'center',
    marginBottom: 12,
    width: 76,
  },
  fileMarkText: {
    fontSize: 12,
    fontWeight: '700',
    letterSpacing: 0.8,
  },
  fileName: {
    fontSize: 20,
    fontWeight: '600',
    textAlign: 'center',
  },
  fileType: {
    fontSize: 13,
    marginTop: 4,
  },
  actions: {
    flexDirection: 'row',
    gap: 10,
  },
  actionButton: {
    alignItems: 'center',
    borderRadius: 8,
    borderWidth: StyleSheet.hairlineWidth,
    flex: 1,
    justifyContent: 'center',
    minHeight: 44,
    paddingHorizontal: 14,
  },
  actionButtonText: {
    fontSize: 14,
    fontWeight: '600',
  },
  actionButtonTextPrimary: {
    color: '#ffffff',
  },
  errorPanel: {
    alignItems: 'center',
    borderRadius: 8,
    borderWidth: StyleSheet.hairlineWidth,
    flexDirection: 'row',
    gap: 12,
    paddingHorizontal: 12,
    paddingVertical: 10,
  },
  errorPanelDark: {
    backgroundColor: '#352022',
  },
  errorPanelLight: {
    backgroundColor: '#fff0ee',
  },
  errorText: {
    flex: 1,
    fontSize: 13,
    lineHeight: 18,
  },
  retryText: {
    color: LinxPalette.warning,
    fontSize: 13,
    fontWeight: '600',
  },
  readOnlyNotice: {
    borderRadius: 8,
    borderWidth: StyleSheet.hairlineWidth,
    padding: 12,
  },
  readOnlyText: {
    fontSize: 13,
    lineHeight: 19,
  },
  previewLoading: {
    alignItems: 'center',
    gap: 8,
    minHeight: 140,
    justifyContent: 'center',
  },
  loadingText: {
    fontSize: 13,
  },
  previewPanel: {
    borderRadius: 9,
    borderWidth: StyleSheet.hairlineWidth,
    gap: 10,
    maxHeight: 420,
    padding: 14,
  },
  previewHeading: {
    fontSize: 14,
    fontWeight: '600',
  },
  previewText: {
    fontSize: 14,
    lineHeight: 21,
  },
  details: {
    borderRadius: 9,
    borderWidth: StyleSheet.hairlineWidth,
    overflow: 'hidden',
  },
  detailRow: {
    borderBottomWidth: StyleSheet.hairlineWidth,
    flexDirection: 'row',
    gap: 14,
    minHeight: 48,
    paddingHorizontal: 12,
    paddingVertical: 12,
  },
  detailLabel: {
    fontSize: 13,
    width: 72,
  },
  detailValue: {
    flex: 1,
    fontSize: 13,
    textAlign: 'right',
  },
});
