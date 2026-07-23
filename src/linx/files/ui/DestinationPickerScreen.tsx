import React, {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
} from 'react';
import {
  ActivityIndicator,
  FlatList,
  Pressable,
  StyleSheet,
  Text,
  useColorScheme,
  View,
  type ListRenderItemInfo,
} from 'react-native';
import { filesCopy } from '../copy';
import type { PodFileEntry } from '../domain/types';
import type { FilesExperienceState } from '../state/useFilesExperience';
import { LinxPalette, linxColors } from '../../ui/LinxPalette';
import {
  displayNameForContainer,
  isContainerEntry,
} from './filePresentation';

export type DestinationMode = 'copy' | 'move';

export interface DestinationPickerScreenProps {
  experience: FilesExperienceState;
  mode: DestinationMode;
  sources: PodFileEntry[];
  onCancel(): void;
  onChoose(destinationContainerUrl: string): void | Promise<void>;
}

function isBlockedDestination(
  destination: string,
  sources: readonly PodFileEntry[],
): boolean {
  return sources.some(source => {
    if (source.url === destination) {
      return true;
    }
    return isContainerEntry(source) && destination.startsWith(source.url);
  });
}

export function DestinationPickerScreen({
  experience,
  mode,
  sources,
  onCancel,
  onChoose,
}: DestinationPickerScreenProps) {
  const isDark = useColorScheme() === 'dark';
  const colors = linxColors(isDark);
  const [stack, setStack] = useState<string[]>(
    experience.podRoot ? [experience.podRoot] : [],
  );
  const [folders, setFolders] = useState<PodFileEntry[]>([]);
  const [loading, setLoading] = useState(false);
  const [choosing, setChoosing] = useState(false);
  const [errorMessage, setErrorMessage] = useState<string>();
  const generationRef = useRef(0);
  const current = stack[stack.length - 1] ?? experience.podRoot;
  const listFolders = experience.listFolders;

  useEffect(() => {
    if (!experience.podRoot) {
      setStack([]);
      return;
    }
    setStack([experience.podRoot]);
  }, [experience.podRoot]);

  useEffect(() => {
    if (!current) {
      setFolders([]);
      return;
    }
    generationRef.current += 1;
    const generation = generationRef.current;
    const controller = new AbortController();
    setLoading(true);
    setErrorMessage(undefined);
    listFolders(current, controller.signal)
      .then(next => {
        if (!controller.signal.aborted && generationRef.current === generation) {
          setFolders(next);
        }
      })
      .catch(error => {
        if (!controller.signal.aborted && generationRef.current === generation) {
          setErrorMessage(
            error instanceof Error ? error.message : String(error),
          );
        }
      })
      .finally(() => {
        if (!controller.signal.aborted && generationRef.current === generation) {
          setLoading(false);
        }
      });
    return () => controller.abort();
  }, [current, listFolders]);

  const blocked = useMemo(
    () => Boolean(current && isBlockedDestination(current, sources)),
    [current, sources],
  );

  const choose = useCallback(async () => {
    if (!current || blocked || choosing) {
      return;
    }
    setChoosing(true);
    try {
      await onChoose(current);
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : String(error));
    } finally {
      setChoosing(false);
    }
  }, [blocked, choosing, current, onChoose]);

  const renderFolder = ({
    item,
  }: ListRenderItemInfo<PodFileEntry>) => (
    <Pressable
      accessibilityLabel={filesCopy.openFolder(item.name)}
      accessibilityRole="button"
      onPress={() => setStack(value => [...value, item.url])}
      style={({ pressed }) => [
        styles.folderRow,
        {
          backgroundColor: pressed ? colors.selected : colors.background,
          borderBottomColor: colors.border,
        },
      ]}>
      <View
        style={[
          styles.folderMark,
          { backgroundColor: colors.selected, borderColor: LinxPalette.accent },
        ]}>
        <Text style={styles.folderMarkText}>{filesCopy.folderMark}</Text>
      </View>
      <Text
        numberOfLines={1}
        style={[styles.folderName, { color: colors.text }]}>
        {item.name}
      </Text>
      <Text style={[styles.disclosure, { color: colors.tertiaryText }]}>›</Text>
    </Pressable>
  );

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
          onPress={
            stack.length > 1
              ? () => setStack(value => value.slice(0, -1))
              : onCancel
          }
          style={styles.headerButton}>
          <Text style={[styles.headerAction, { color: LinxPalette.accent }]}>
            {stack.length > 1 ? filesCopy.back : filesCopy.cancel}
          </Text>
        </Pressable>
        <View style={styles.headerTitleWrap}>
          <Text style={[styles.headerTitle, { color: colors.text }]}>
            {mode === 'copy' ? filesCopy.copyTo : filesCopy.moveTo}
          </Text>
          <Text
            numberOfLines={1}
            style={[styles.headerSubtitle, { color: colors.secondaryText }]}>
            {current
              ? displayNameForContainer(current, experience.podRoot)
              : filesCopy.rootFolder}
          </Text>
        </View>
        <Pressable
          accessibilityRole="button"
          disabled={blocked || choosing || !current}
          onPress={() => {
            choose().catch(() => undefined);
          }}
          style={styles.headerButton}
          testID="destination-choose-button">
          {choosing ? (
            <ActivityIndicator color={LinxPalette.accent} size="small" />
          ) : (
            <Text
              style={[
                styles.headerAction,
                { color: LinxPalette.accent },
                blocked || !current ? styles.headerActionDisabled : null,
              ]}>
              {filesCopy.chooseFolder}
            </Text>
          )}
        </Pressable>
      </View>

      {blocked ? (
        <View
          style={[
            styles.notice,
            { backgroundColor: colors.elevatedSurface, borderColor: colors.border },
          ]}>
          <Text style={[styles.noticeText, { color: colors.secondaryText }]}>
            {filesCopy.blockedDestination}
          </Text>
        </View>
      ) : null}
      {errorMessage ? (
        <View
          style={[
            styles.notice,
            { backgroundColor: colors.elevatedSurface, borderColor: LinxPalette.warning },
          ]}>
          <Text accessibilityRole="alert" style={[styles.noticeText, { color: colors.text }]}>
            {errorMessage}
          </Text>
        </View>
      ) : null}

      {loading && folders.length === 0 ? (
        <View style={styles.centerState}>
          <ActivityIndicator color={LinxPalette.accent} />
          <Text style={[styles.stateText, { color: colors.secondaryText }]}>
            {filesCopy.loadingFolder}
          </Text>
        </View>
      ) : (
        <FlatList
          contentContainerStyle={
            folders.length === 0 ? styles.emptyList : styles.list
          }
          data={folders}
          keyExtractor={item => item.url}
          ListEmptyComponent={
            <View style={styles.centerState}>
              <Text style={[styles.emptyTitle, { color: colors.text }]}>
                {filesCopy.noFoldersTitle}
              </Text>
              <Text style={[styles.stateText, { color: colors.secondaryText }]}>
                {filesCopy.noFoldersBody}
              </Text>
            </View>
          }
          renderItem={renderFolder}
        />
      )}
    </View>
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
    minWidth: 74,
    paddingHorizontal: 6,
  },
  headerAction: {
    fontSize: 14,
    fontWeight: '600',
    textAlign: 'center',
  },
  headerActionDisabled: {
    opacity: 0.4,
  },
  headerTitleWrap: {
    alignItems: 'center',
    flex: 1,
  },
  headerTitle: {
    fontSize: 16,
    fontWeight: '600',
  },
  headerSubtitle: {
    fontSize: 11,
    marginTop: 2,
    maxWidth: 190,
  },
  notice: {
    borderBottomWidth: StyleSheet.hairlineWidth,
    paddingHorizontal: 16,
    paddingVertical: 9,
  },
  noticeText: {
    fontSize: 13,
    lineHeight: 18,
  },
  folderRow: {
    alignItems: 'center',
    borderBottomWidth: StyleSheet.hairlineWidth,
    flexDirection: 'row',
    minHeight: 58,
    paddingHorizontal: 14,
  },
  folderMark: {
    alignItems: 'center',
    borderRadius: 7,
    borderWidth: StyleSheet.hairlineWidth,
    height: 32,
    justifyContent: 'center',
    marginRight: 12,
    width: 40,
  },
  folderMarkText: {
    color: LinxPalette.accent,
    fontSize: 9,
    fontWeight: '700',
  },
  folderName: {
    flex: 1,
    fontSize: 15,
    fontWeight: '500',
  },
  disclosure: {
    fontSize: 27,
    fontWeight: '300',
  },
  list: {
    paddingBottom: 24,
  },
  emptyList: {
    flexGrow: 1,
    justifyContent: 'center',
  },
  centerState: {
    alignItems: 'center',
    gap: 8,
    justifyContent: 'center',
    minHeight: 180,
    paddingHorizontal: 30,
  },
  emptyTitle: {
    fontSize: 16,
    fontWeight: '600',
  },
  stateText: {
    fontSize: 14,
    textAlign: 'center',
  },
});
