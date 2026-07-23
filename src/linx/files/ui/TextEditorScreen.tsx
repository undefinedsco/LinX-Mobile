import React, {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
} from 'react';
import {
  ActivityIndicator,
  Alert,
  BackHandler,
  KeyboardAvoidingView,
  Platform,
  Pressable,
  StyleSheet,
  Text,
  TextInput,
  useColorScheme,
  View,
} from 'react-native';
import { filesCopy } from '../copy';
import type { PodFileEntry, PodTextDocument } from '../domain/types';
import type { FilesExperienceState } from '../state/useFilesExperience';
import { LinxPalette, linxColors } from '../../ui/LinxPalette';
import { documentContents, documentIsReadOnly } from './filePresentation';

export interface TextEditorScreenProps {
  experience: FilesExperienceState;
  entry: PodFileEntry;
  onClose(): void;
  onSaved?(document: PodTextDocument): void;
}

export interface TextEditorViewProps {
  entry: PodFileEntry;
  draft: string;
  isDark: boolean;
  loading: boolean;
  saving: boolean;
  readOnly: boolean;
  dirty: boolean;
  errorMessage?: string;
  conflict: boolean;
  onChangeText(value: string): void;
  onClose(): void;
  onReload(): void;
  onSave(): void;
}

export function TextEditorView({
  entry,
  draft,
  isDark,
  loading,
  saving,
  readOnly,
  dirty,
  errorMessage,
  conflict,
  onChangeText,
  onClose,
  onReload,
  onSave,
}: TextEditorViewProps) {
  const colors = linxColors(isDark);
  return (
    <KeyboardAvoidingView
      behavior={Platform.OS === 'ios' ? 'padding' : undefined}
      style={[styles.container, { backgroundColor: colors.background }]}>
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
          accessibilityState={{ disabled: saving }}
          disabled={saving}
          onPress={onClose}
          style={[
            styles.headerButton,
            saving ? styles.headerButtonDisabled : null,
          ]}
          testID="text-editor-close">
          <Text style={[styles.headerAction, { color: LinxPalette.accent }]}>
            {filesCopy.close}
          </Text>
        </Pressable>
        <View style={styles.titleWrap}>
          <Text numberOfLines={1} style={[styles.title, { color: colors.text }]}>
            {entry.name}
          </Text>
          <Text
            style={[styles.subtitle, { color: colors.secondaryText }]}>
            {readOnly
              ? filesCopy.readOnly
              : dirty
                ? filesCopy.edited
                : filesCopy.upToDate}
          </Text>
        </View>
        <Pressable
          accessibilityRole="button"
          disabled={!dirty || saving || loading || readOnly}
          onPress={onSave}
          style={styles.headerButton}
          testID="text-editor-save">
          {saving ? (
            <ActivityIndicator color={LinxPalette.accent} size="small" />
          ) : (
            <Text
              style={[
                styles.headerAction,
                { color: LinxPalette.accent },
                !dirty || loading || readOnly
                  ? styles.headerActionDisabled
                  : null,
              ]}>
              {filesCopy.save}
            </Text>
          )}
        </Pressable>
      </View>

      {errorMessage ? (
        <View
            style={[
              styles.errorPanel,
              isDark ? styles.errorPanelDark : styles.errorPanelLight,
              { borderBottomColor: LinxPalette.warning },
          ]}>
          <Text accessibilityRole="alert" style={[styles.errorText, { color: colors.text }]}>
            {conflict ? filesCopy.changedOnServer : errorMessage}
          </Text>
          <Pressable accessibilityRole="button" onPress={onReload}>
            <Text style={[styles.reloadText, { color: LinxPalette.warning }]}>
              {filesCopy.reload}
            </Text>
          </Pressable>
        </View>
      ) : null}

      {loading ? (
        <View style={styles.loadingState}>
          <ActivityIndicator color={LinxPalette.accent} />
          <Text style={[styles.loadingText, { color: colors.secondaryText }]}>
            {filesCopy.loadingFile}
          </Text>
        </View>
      ) : (
        <TextInput
          accessibilityLabel={filesCopy.contentsOf(entry.name)}
          autoCapitalize="none"
          autoCorrect={false}
          editable={!readOnly && !saving}
          multiline
          onChangeText={onChangeText}
          scrollEnabled
          selectionColor={LinxPalette.accent}
          style={[
            styles.editor,
            {
              backgroundColor: colors.background,
              color: colors.text,
            },
          ]}
          testID="text-editor-input"
          textAlignVertical="top"
          value={draft}
        />
      )}
    </KeyboardAvoidingView>
  );
}

export function TextEditorScreen({
  experience,
  entry,
  onClose,
  onSaved,
}: TextEditorScreenProps) {
  const isDark = useColorScheme() === 'dark';
  const [document, setDocument] = useState<PodTextDocument>();
  const [draft, setDraft] = useState('');
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [errorMessage, setErrorMessage] = useState<string>();
  const [conflict, setConflict] = useState(false);
  const entryRef = useRef(entry);
  const loadGenerationRef = useRef(0);
  const savingRef = useRef(false);
  const readText = experience.readText;
  const saveText = experience.saveText;
  entryRef.current = entry;

  const original = document ? documentContents(document) : '';
  const dirty = document != null && draft !== original;

  const load = useCallback(async (requestedUrl: string, signal?: AbortSignal) => {
    loadGenerationRef.current += 1;
    const generation = loadGenerationRef.current;
    setLoading(true);
    setErrorMessage(undefined);
    setConflict(false);
    try {
      const loaded = await readText(entryRef.current, signal);
      if (
        signal?.aborted ||
        generation !== loadGenerationRef.current ||
        entryRef.current.url !== requestedUrl
      ) {
        return;
      }
      setDocument(loaded);
      setDraft(documentContents(loaded));
    } catch (error) {
      if (!signal?.aborted && generation === loadGenerationRef.current) {
        setErrorMessage(error instanceof Error ? error.message : String(error));
      }
    } finally {
      if (!signal?.aborted && generation === loadGenerationRef.current) {
        setLoading(false);
      }
    }
  }, [readText]);

  useEffect(() => {
    const controller = new AbortController();
    load(entry.url, controller.signal).catch(() => undefined);
    return () => controller.abort();
  }, [entry.url, load]);

  const close = useCallback(() => {
    if (savingRef.current) {
      return;
    }
    if (!dirty) {
      onClose();
      return;
    }
    Alert.alert(
      filesCopy.discardChangesTitle,
      filesCopy.discardChangesBody,
      [
        { text: filesCopy.cancel, style: 'cancel' },
        {
          text: filesCopy.discard,
          style: 'destructive',
          onPress: () => {
            if (!savingRef.current) {
              onClose();
            }
          },
        },
      ],
    );
  }, [dirty, onClose]);

  useEffect(() => {
    if (Platform.OS !== 'android') {
      return undefined;
    }
    const subscription = BackHandler.addEventListener(
      'hardwareBackPress',
      () => {
        close();
        return true;
      },
    );
    return () => subscription.remove();
  }, [close]);

  const save = useCallback(async () => {
    if (
      !document ||
      !dirty ||
      savingRef.current ||
      documentIsReadOnly(document)
    ) {
      return;
    }
    savingRef.current = true;
    setSaving(true);
    setErrorMessage(undefined);
    setConflict(false);
    try {
      const saved = await saveText(document, draft);
      setDocument(saved);
      setDraft(documentContents(saved));
      onSaved?.(saved);
    } catch (error) {
      const code =
        typeof error === 'object' && error !== null && 'code' in error
          ? String(error.code)
          : '';
      setConflict(code === 'conflict');
      setErrorMessage(error instanceof Error ? error.message : String(error));
    } finally {
      savingRef.current = false;
      setSaving(false);
    }
  }, [document, draft, dirty, onSaved, saveText]);

  const readOnly = useMemo(
    () => (document ? documentIsReadOnly(document) : false),
    [document],
  );

  return (
    <TextEditorView
      conflict={conflict}
      dirty={dirty}
      draft={draft}
      entry={entry}
      errorMessage={errorMessage}
      isDark={isDark}
      loading={loading}
      onChangeText={setDraft}
      onClose={close}
      onReload={() => {
        load(entry.url).catch(() => undefined);
      }}
      onSave={() => {
        save().catch(() => undefined);
      }}
      readOnly={readOnly}
      saving={saving}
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
    paddingHorizontal: 6,
  },
  headerButtonDisabled: {
    opacity: 0.4,
  },
  headerAction: {
    fontSize: 14,
    fontWeight: '600',
  },
  headerActionDisabled: {
    opacity: 0.4,
  },
  titleWrap: {
    alignItems: 'center',
    flex: 1,
  },
  title: {
    fontSize: 16,
    fontWeight: '600',
    maxWidth: 220,
  },
  subtitle: {
    fontSize: 11,
    marginTop: 2,
  },
  errorPanel: {
    alignItems: 'center',
    borderBottomWidth: StyleSheet.hairlineWidth,
    flexDirection: 'row',
    gap: 12,
    minHeight: 46,
    paddingHorizontal: 14,
    paddingVertical: 8,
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
  reloadText: {
    fontSize: 13,
    fontWeight: '600',
  },
  loadingState: {
    alignItems: 'center',
    flex: 1,
    gap: 10,
    justifyContent: 'center',
  },
  loadingText: {
    fontSize: 14,
  },
  editor: {
    flex: 1,
    fontFamily: Platform.select({ ios: 'Menlo', android: 'monospace' }),
    fontSize: 14,
    lineHeight: 21,
    padding: 16,
  },
});
