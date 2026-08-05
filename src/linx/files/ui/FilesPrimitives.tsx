import React, { useRef } from 'react';
import {
  ActivityIndicator,
  FlatList,
  Pressable,
  RefreshControl,
  ScrollView,
  StyleSheet,
  Text,
  TextInput,
  View,
  type ListRenderItemInfo,
} from 'react-native';
import type { PodFileEntry, TransferProgress } from '../domain/types';
import { filesCopy } from '../copy';
import { LinxPalette, linxColors } from '../../ui/LinxPalette';
import {
  entryModifiedAt,
  entrySize,
  fileKindMark,
  fileTypeLabel,
  formatFileSize,
  formatModifiedAt,
  isContainerEntry,
  transferProgressValues,
} from './filePresentation';
import type { FilesLoadState } from '../state/useFilesExperience';
import type { FilesPrimaryScope } from '../state/useFilesExperience';

export type FilesViewMode = 'list' | 'grid';

export function FilesScopeBar({
  activeScope,
  isDark,
  viewMode,
  onChangeScope,
  onChangeViewMode,
}: {
  activeScope: FilesPrimaryScope;
  isDark: boolean;
  viewMode: FilesViewMode;
  onChangeScope(value: FilesPrimaryScope): void;
  onChangeViewMode(value: FilesViewMode): void;
}) {
  const colors = linxColors(isDark);
  const scopes: Array<{ value: FilesPrimaryScope; label: string }> = [
    { value: 'all', label: '全部' },
    { value: 'recent', label: '最近' },
    { value: 'chat-files', label: 'Chat Files' },
  ];
  return (
    <View style={[styles.scopeBar, { borderBottomColor: colors.border }]}>
      <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={styles.scopeScroll}>
        {scopes.map(scope => (
          <Pressable
            accessibilityRole="button"
            accessibilityState={{ selected: activeScope === scope.value }}
            key={scope.value}
            onPress={() => onChangeScope(scope.value)}
            style={[
              styles.scopeChip,
              {
                backgroundColor: activeScope === scope.value ? colors.selected : colors.surface,
                borderColor: activeScope === scope.value ? LinxPalette.accent : colors.border,
              },
            ]}>
            <Text style={[styles.scopeChipText, { color: colors.text }]}>{scope.label}</Text>
          </Pressable>
        ))}
      </ScrollView>
      <Pressable
        accessibilityLabel={viewMode === 'list' ? '切换网格视图' : '切换列表视图'}
        accessibilityRole="button"
        onPress={() => onChangeViewMode(viewMode === 'list' ? 'grid' : 'list')}
        style={[styles.viewToggle, { borderColor: colors.border }]}>
        <Text style={{ color: colors.text }}>{viewMode === 'list' ? '▦' : '☷'}</Text>
      </Pressable>
    </View>
  );
}

export function FilesFilterBar({
  activeMimeGroup,
  activeTag,
  isDark,
  tags,
  onMimeGroup,
  onTag,
}: {
  activeMimeGroup: string;
  activeTag: string | null;
  isDark: boolean;
  tags: string[];
  onMimeGroup(value: string): void;
  onTag(value: string | null): void;
}) {
  const colors = linxColors(isDark);
  const values = [
    ['all', '所有类型'],
    ['text', '文本'],
    ['structured', '结构化'],
    ['media', '媒体'],
  ];
  return (
    <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={styles.filterScroll}>
      {values.map(([value, label]) => (
        <Pressable key={value} onPress={() => onMimeGroup(value)} style={styles.filterButton}>
          <Text style={{ color: activeMimeGroup === value ? LinxPalette.accent : colors.secondaryText }}>{label}</Text>
        </Pressable>
      ))}
      {tags.map(tag => (
        <Pressable key={tag} onPress={() => onTag(activeTag === tag ? null : tag)} style={styles.filterButton}>
          <Text style={{ color: activeTag === tag ? LinxPalette.accent : colors.secondaryText }}>#{tag}</Text>
        </Pressable>
      ))}
    </ScrollView>
  );
}

export interface FilesMessageBannerProps {
  isDark: boolean;
  kind: 'error' | 'status';
  message: string;
  onDismiss(): void;
}

export function FilesMessageBanner({
  isDark,
  kind,
  message,
  onDismiss,
}: FilesMessageBannerProps) {
  const colors = linxColors(isDark);
  const destructive = kind === 'error';
  return (
    <View
      style={[
        styles.banner,
        {
          backgroundColor: destructive
            ? isDark
              ? '#352022'
              : '#fff0ee'
            : colors.elevatedSurface,
          borderColor: destructive ? LinxPalette.warning : colors.border,
        },
      ]}>
      <Text
        accessibilityRole={destructive ? 'alert' : undefined}
        style={[styles.bannerText, { color: colors.text }]}>
        {message}
      </Text>
      <Pressable
        accessibilityLabel={filesCopy.dismissMessage}
        accessibilityRole="button"
        hitSlop={10}
        onPress={onDismiss}
        style={styles.bannerDismiss}>
        <Text
          style={[
            styles.bannerDismissText,
            { color: destructive ? LinxPalette.warning : LinxPalette.accent },
          ]}>
          {filesCopy.close}
        </Text>
      </Pressable>
    </View>
  );
}

export interface FilesSearchBarProps {
  isDark: boolean;
  value: string;
  onChangeText(value: string): void;
  onSort(): void;
}

export function FilesSearchBar({
  isDark,
  value,
  onChangeText,
  onSort,
}: FilesSearchBarProps) {
  const colors = linxColors(isDark);
  return (
    <View style={styles.searchRow}>
      <TextInput
        accessibilityLabel={filesCopy.searchPlaceholder}
        autoCapitalize="none"
        autoCorrect={false}
        clearButtonMode="while-editing"
        onChangeText={onChangeText}
        placeholder={filesCopy.searchPlaceholder}
        placeholderTextColor={colors.tertiaryText}
        returnKeyType="search"
        style={[
          styles.searchInput,
          {
            backgroundColor: colors.input,
            borderColor: colors.border,
            color: colors.text,
          },
        ]}
        testID="files-search-input"
        value={value}
      />
      <Pressable
        accessibilityLabel={filesCopy.sort}
        accessibilityRole="button"
        onPress={onSort}
        style={({ pressed }) => [
          styles.squareButton,
          {
            backgroundColor: pressed ? colors.selected : colors.surface,
            borderColor: colors.border,
          },
        ]}
        testID="files-sort-button">
        <Text style={[styles.squareButtonText, { color: colors.text }]}>⇅</Text>
      </Pressable>
    </View>
  );
}

export interface FileRowProps {
  entry: PodFileEntry;
  isDark: boolean;
  selected: boolean;
  selectionMode: boolean;
  onPress(): void;
  onLongPress(): void;
  onMore(): void;
  favorite?: boolean;
  grid?: boolean;
  onToggleFavorite?(): void;
}

export function FileRow({
  entry,
  isDark,
  selected,
  selectionMode,
  onPress,
  onLongPress,
  onMore,
  favorite = false,
  grid = false,
  onToggleFavorite,
}: FileRowProps) {
  const colors = linxColors(isDark);
  const isFolder = isContainerEntry(entry);
  const didLongPress = useRef(false);
  const size = formatFileSize(entrySize(entry));
  const modified = formatModifiedAt(entryModifiedAt(entry));
  const details = [isFolder ? undefined : fileTypeLabel(entry), size, modified]
    .filter(Boolean)
    .join(' · ');

  return (
    <Pressable
      accessibilityLabel={
        selectionMode
          ? selected
            ? filesCopy.deselectItem(entry.name)
            : filesCopy.selectItem(entry.name)
          : isFolder
            ? filesCopy.openFolder(entry.name)
            : filesCopy.openFile(entry.name)
      }
      accessibilityRole="button"
      accessibilityState={{ selected }}
      delayLongPress={350}
      onLongPress={() => {
        didLongPress.current = true;
        onLongPress();
      }}
      onPress={() => {
        if (!didLongPress.current) {
          onPress();
        }
      }}
      onPressIn={() => {
        didLongPress.current = false;
      }}
      style={({ pressed }) => [
        styles.fileRow,
        grid && styles.fileGridItem,
        {
          backgroundColor: selected
            ? colors.selected
            : pressed
              ? colors.elevatedSurface
              : colors.background,
          borderBottomColor: colors.border,
        },
      ]}
      testID={`file-row-${entry.url}`}>
      {selectionMode ? (
        <View
          style={[
            styles.selectionMark,
            selected
              ? styles.selectionMarkSelected
              : {
                  borderColor: colors.tertiaryText,
                },
          ]}>
          <Text style={styles.selectionMarkText}>{selected ? '✓' : ''}</Text>
        </View>
      ) : null}
      <View
        style={[
          styles.fileMark,
          {
            backgroundColor: isFolder ? colors.selected : colors.elevatedSurface,
            borderColor: isFolder ? LinxPalette.accent : colors.border,
          },
        ]}>
        <Text
          numberOfLines={1}
          style={[
            styles.fileMarkText,
            { color: isFolder ? LinxPalette.accent : colors.secondaryText },
          ]}>
          {fileKindMark(entry)}
        </Text>
      </View>
      <View style={styles.fileText}>
        <Text
          numberOfLines={1}
          style={[styles.fileName, { color: colors.text }]}>
          {entry.name}
        </Text>
        <Text
          numberOfLines={1}
          style={[styles.fileMetadata, { color: colors.secondaryText }]}>
          {entry.metadataWarning
            ? filesCopy.detailsUnavailable
            : details || (isFolder ? filesCopy.folder : filesCopy.file)}
        </Text>
      </View>
      {isFolder && !selectionMode ? (
        <Text
          accessibilityElementsHidden
          style={[styles.disclosure, { color: colors.tertiaryText }]}>
          ›
        </Text>
      ) : null}
      {!selectionMode ? (
        <Pressable
          accessibilityLabel={favorite ? `取消收藏 ${entry.name}` : `收藏 ${entry.name}`}
          accessibilityRole="button"
          hitSlop={8}
          onPress={event => {
            event.stopPropagation();
            onToggleFavorite?.();
          }}
          style={styles.favoriteButton}>
          <Text style={{ color: favorite ? LinxPalette.accent : colors.tertiaryText }}>{favorite ? '★' : '☆'}</Text>
        </Pressable>
      ) : null}
      {!selectionMode ? (
        <Pressable
          accessibilityLabel={filesCopy.moreActions(entry.name)}
          accessibilityRole="button"
          hitSlop={8}
          onPress={event => {
            event.stopPropagation();
            onMore();
          }}
          style={({ pressed }) => [
            styles.moreButton,
            pressed && { backgroundColor: colors.selected },
          ]}>
          <Text style={[styles.moreButtonText, { color: colors.secondaryText }]}>
            •••
          </Text>
        </Pressable>
      ) : null}
    </Pressable>
  );
}

export interface FilesListProps {
  entries: PodFileEntry[];
  isDark: boolean;
  loadState: FilesLoadState;
  refreshing: boolean;
  searchActive: boolean;
  selectedUrls: ReadonlySet<string>;
  selectionMode: boolean;
  onRefresh(): void;
  onRetry(): void;
  onOpen(entry: PodFileEntry): void;
  onToggle(entry: PodFileEntry): void;
  onMore(entry: PodFileEntry): void;
  onAdd(): void;
  favoriteUrls?: ReadonlySet<string>;
  onToggleFavorite?(entry: PodFileEntry): void;
  viewMode?: FilesViewMode;
}

export function FilesList({
  entries,
  isDark,
  loadState,
  refreshing,
  searchActive,
  selectedUrls,
  selectionMode,
  onRefresh,
  onRetry,
  onOpen,
  onToggle,
  onMore,
  onAdd,
  favoriteUrls = new Set(),
  onToggleFavorite,
  viewMode = 'list',
}: FilesListProps) {
  const colors = linxColors(isDark);
  const renderItem = ({ item }: ListRenderItemInfo<PodFileEntry>) => (
    <FileRow
      entry={item}
      isDark={isDark}
      onLongPress={() => onToggle(item)}
      onMore={() => onMore(item)}
      favorite={favoriteUrls.has(item.url)}
      grid={viewMode === 'grid'}
      onToggleFavorite={() => onToggleFavorite?.(item)}
      onPress={() => (selectionMode ? onToggle(item) : onOpen(item))}
      selected={selectedUrls.has(item.url)}
      selectionMode={selectionMode}
    />
  );

  if (loadState === 'loading' && entries.length === 0) {
    return (
      <View style={styles.centerState}>
        <ActivityIndicator color={LinxPalette.accent} />
        <Text style={[styles.stateTitle, { color: colors.text }]}>
          {filesCopy.loadingFolder}
        </Text>
      </View>
    );
  }

  if (loadState === 'error' && entries.length === 0) {
    return (
      <View style={styles.centerState}>
        <Text style={[styles.stateTitle, { color: colors.text }]}>
          {filesCopy.unableToLoadFolderTitle}
        </Text>
        <Text style={[styles.stateBody, { color: colors.secondaryText }]}>
          {filesCopy.unableToLoadFolderBody}
        </Text>
        <Pressable
          accessibilityRole="button"
          onPress={onRetry}
          style={styles.primaryButton}
          testID="files-retry-button">
          <Text style={styles.primaryButtonText}>{filesCopy.retry}</Text>
        </Pressable>
      </View>
    );
  }

  return (
    <FlatList
      key={viewMode}
      contentContainerStyle={[
        styles.listContent,
        entries.length === 0 && styles.emptyListContent,
      ]}
      data={entries}
      numColumns={viewMode === 'grid' ? 2 : 1}
      columnWrapperStyle={viewMode === 'grid' ? styles.gridColumns : undefined}
      keyExtractor={entry => entry.url}
      keyboardDismissMode="on-drag"
      keyboardShouldPersistTaps="handled"
      ListEmptyComponent={
        <View style={styles.centerState}>
          <Text style={[styles.stateTitle, { color: colors.text }]}>
            {searchActive
              ? filesCopy.noSearchTitle
              : filesCopy.noFilesTitle}
          </Text>
          <Text style={[styles.stateBody, { color: colors.secondaryText }]}>
            {searchActive ? filesCopy.noSearchBody : filesCopy.noFilesBody}
          </Text>
          {!searchActive ? (
            <Pressable
              accessibilityRole="button"
              onPress={onAdd}
              style={styles.primaryButton}>
              <Text style={styles.primaryButtonText}>{filesCopy.add}</Text>
            </Pressable>
          ) : null}
        </View>
      }
      refreshControl={
        <RefreshControl
          colors={[LinxPalette.accent]}
          onRefresh={onRefresh}
          refreshing={refreshing}
          tintColor={LinxPalette.accent}
          title={filesCopy.refresh}
        />
      }
      renderItem={renderItem}
      testID="files-list"
    />
  );
}

export interface SelectionToolbarProps {
  count: number;
  isDark: boolean;
  busy: boolean;
  onCancel(): void;
  onSelectAll(): void;
  onCopy(): void;
  onMove(): void;
  onDelete(): void;
}

export function SelectionToolbar({
  count,
  isDark,
  busy,
  onCancel,
  onSelectAll,
  onCopy,
  onMove,
  onDelete,
}: SelectionToolbarProps) {
  const colors = linxColors(isDark);
  return (
    <View
      style={[
        styles.selectionToolbar,
        { backgroundColor: colors.backgroundAlt, borderColor: colors.border },
      ]}>
      <View style={styles.selectionToolbarHeader}>
        <Text style={[styles.selectionCount, { color: colors.text }]}>
          {filesCopy.selectedCount(count)}
        </Text>
        <Pressable accessibilityRole="button" onPress={onCancel}>
          <Text style={[styles.toolbarAction, { color: LinxPalette.accent }]}>
            {filesCopy.cancel}
          </Text>
        </Pressable>
      </View>
      <View style={styles.selectionActions}>
        <ToolbarButton
          disabled={busy}
          isDark={isDark}
          label={filesCopy.selectAll}
          onPress={onSelectAll}
        />
        <ToolbarButton
          disabled={busy}
          isDark={isDark}
          label={filesCopy.copy}
          onPress={onCopy}
        />
        <ToolbarButton
          disabled={busy}
          isDark={isDark}
          label={filesCopy.move}
          onPress={onMove}
        />
        <ToolbarButton
          destructive
          disabled={busy}
          isDark={isDark}
          label={filesCopy.delete}
          onPress={onDelete}
        />
      </View>
    </View>
  );
}

function ToolbarButton({
  label,
  isDark,
  destructive = false,
  disabled,
  onPress,
}: {
  label: string;
  isDark: boolean;
  destructive?: boolean;
  disabled: boolean;
  onPress(): void;
}) {
  const colors = linxColors(isDark);
  return (
    <Pressable
      accessibilityRole="button"
      disabled={disabled}
      onPress={onPress}
      style={({ pressed }) => [
        styles.toolbarButton,
        {
          backgroundColor: pressed ? colors.selected : colors.surface,
          borderColor: colors.border,
          opacity: disabled ? 0.45 : 1,
        },
      ]}>
      <Text
        style={[
          styles.toolbarButtonText,
          { color: destructive ? LinxPalette.warning : colors.text },
        ]}>
        {label}
      </Text>
    </Pressable>
  );
}

export function UploadProgressBar({
  isDark,
  progress,
  onCancel,
}: {
  isDark: boolean;
  progress: TransferProgress;
  onCancel(): void;
}) {
  const colors = linxColors(isDark);
  const values = transferProgressValues(progress);
  if (!values) {
    return null;
  }
  const hasByteProgress =
    values.transferredBytes !== undefined &&
    values.totalBytes !== undefined &&
    values.totalBytes > 0;
  const fraction =
    hasByteProgress
      ? Math.min(1, values.transferredBytes! / values.totalBytes!)
      : values.total > 0
        ? Math.min(1, values.completed / values.total)
        : 0;
  const progressLabel = hasByteProgress
    ? filesCopy.uploadProgressWithBytes(
        values.completed,
        values.total,
        formatFileSize(values.transferredBytes) ?? filesCopy.unknown,
        formatFileSize(values.totalBytes) ?? filesCopy.unknown,
      )
    : filesCopy.uploadProgress(values.completed, values.total);
  return (
    <View
      style={[
        styles.progressPanel,
        { backgroundColor: colors.backgroundAlt, borderColor: colors.border },
      ]}>
      <View style={styles.progressHeader}>
        <Text style={[styles.progressLabel, { color: colors.text }]}>
          {progressLabel}
        </Text>
        <Pressable accessibilityRole="button" onPress={onCancel}>
          <Text style={[styles.toolbarAction, { color: LinxPalette.accent }]}>
            {filesCopy.cancel}
          </Text>
        </Pressable>
      </View>
      <View style={[styles.progressTrack, { backgroundColor: colors.border }]}>
        <View
          style={[
            styles.progressFill,
            { transform: [{ scaleX: fraction }] },
          ]}
        />
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  scopeBar: {
    alignItems: 'center',
    borderBottomWidth: StyleSheet.hairlineWidth,
    flexDirection: 'row',
    gap: 8,
    minHeight: 48,
    paddingHorizontal: 10,
  },
  scopeScroll: { gap: 8, paddingVertical: 7 },
  scopeChip: {
    borderRadius: 16,
    borderWidth: StyleSheet.hairlineWidth,
    justifyContent: 'center',
    minHeight: 32,
    paddingHorizontal: 12,
  },
  scopeChipText: { fontSize: 13, fontWeight: '600' },
  viewToggle: {
    alignItems: 'center',
    borderRadius: 8,
    borderWidth: StyleSheet.hairlineWidth,
    height: 34,
    justifyContent: 'center',
    width: 38,
  },
  filterScroll: { gap: 12, minHeight: 34, paddingHorizontal: 14, paddingVertical: 6 },
  filterButton: { justifyContent: 'center', minHeight: 28 },
  banner: {
    alignItems: 'center',
    borderBottomWidth: StyleSheet.hairlineWidth,
    flexDirection: 'row',
    gap: 12,
    minHeight: 44,
    paddingHorizontal: 16,
    paddingVertical: 8,
  },
  bannerText: {
    flex: 1,
    fontSize: 13,
    lineHeight: 18,
  },
  bannerDismiss: {
    minHeight: 32,
    justifyContent: 'center',
  },
  bannerDismissText: {
    fontSize: 13,
    fontWeight: '600',
  },
  searchRow: {
    flexDirection: 'row',
    gap: 8,
    paddingHorizontal: 12,
    paddingVertical: 8,
  },
  searchInput: {
    borderRadius: 8,
    borderWidth: StyleSheet.hairlineWidth,
    flex: 1,
    fontSize: 15,
    height: 40,
    paddingHorizontal: 12,
    paddingVertical: 8,
  },
  squareButton: {
    alignItems: 'center',
    borderRadius: 8,
    borderWidth: StyleSheet.hairlineWidth,
    height: 40,
    justifyContent: 'center',
    width: 42,
  },
  squareButtonText: {
    fontSize: 19,
    fontWeight: '600',
  },
  fileRow: {
    alignItems: 'center',
    borderBottomWidth: StyleSheet.hairlineWidth,
    flexDirection: 'row',
    minHeight: 64,
    paddingHorizontal: 12,
    paddingVertical: 8,
  },
  fileGridItem: {
    borderBottomWidth: 0,
    borderRadius: 12,
    borderWidth: StyleSheet.hairlineWidth,
    flex: 1,
    margin: 6,
    minHeight: 116,
  },
  gridColumns: { paddingHorizontal: 6 },
  selectionMark: {
    backgroundColor: 'transparent',
    alignItems: 'center',
    borderRadius: 10,
    borderWidth: 1.5,
    height: 20,
    justifyContent: 'center',
    marginRight: 10,
    width: 20,
  },
  selectionMarkSelected: {
    backgroundColor: LinxPalette.accent,
    borderColor: LinxPalette.accent,
  },
  selectionMarkText: {
    color: '#ffffff',
    fontSize: 12,
    fontWeight: '700',
  },
  fileMark: {
    alignItems: 'center',
    borderRadius: 7,
    borderWidth: StyleSheet.hairlineWidth,
    height: 36,
    justifyContent: 'center',
    marginRight: 12,
    width: 42,
  },
  fileMarkText: {
    fontSize: 9,
    fontWeight: '700',
    letterSpacing: 0.5,
  },
  fileText: {
    flex: 1,
    gap: 3,
  },
  fileName: {
    fontSize: 15,
    fontWeight: '500',
  },
  fileMetadata: {
    fontSize: 12,
  },
  disclosure: {
    fontSize: 27,
    fontWeight: '300',
    marginLeft: 8,
  },
  favoriteButton: {
    alignItems: 'center',
    height: 36,
    justifyContent: 'center',
    marginLeft: 4,
    width: 30,
  },
  moreButton: {
    alignItems: 'center',
    borderRadius: 7,
    height: 36,
    justifyContent: 'center',
    marginLeft: 6,
    width: 40,
  },
  moreButtonText: {
    fontSize: 14,
    fontWeight: '700',
    letterSpacing: 1,
  },
  listContent: {
    flexGrow: 1,
    paddingBottom: 24,
  },
  emptyListContent: {
    justifyContent: 'center',
  },
  centerState: {
    alignItems: 'center',
    gap: 10,
    justifyContent: 'center',
    minHeight: 240,
    paddingHorizontal: 40,
  },
  stateTitle: {
    fontSize: 17,
    fontWeight: '600',
    textAlign: 'center',
  },
  stateBody: {
    fontSize: 14,
    lineHeight: 20,
    maxWidth: 320,
    textAlign: 'center',
  },
  primaryButton: {
    backgroundColor: LinxPalette.accent,
    borderRadius: 8,
    minHeight: 40,
    justifyContent: 'center',
    marginTop: 6,
    paddingHorizontal: 16,
  },
  primaryButtonText: {
    color: '#ffffff',
    fontSize: 14,
    fontWeight: '600',
  },
  selectionToolbar: {
    borderTopWidth: StyleSheet.hairlineWidth,
    gap: 10,
    paddingHorizontal: 12,
    paddingVertical: 10,
  },
  selectionToolbarHeader: {
    alignItems: 'center',
    flexDirection: 'row',
    justifyContent: 'space-between',
  },
  selectionCount: {
    fontSize: 15,
    fontWeight: '600',
  },
  toolbarAction: {
    fontSize: 14,
    fontWeight: '600',
  },
  selectionActions: {
    flexDirection: 'row',
    gap: 7,
  },
  toolbarButton: {
    alignItems: 'center',
    borderRadius: 7,
    borderWidth: StyleSheet.hairlineWidth,
    flex: 1,
    justifyContent: 'center',
    minHeight: 38,
    paddingHorizontal: 8,
  },
  toolbarButtonText: {
    fontSize: 13,
    fontWeight: '600',
  },
  progressPanel: {
    borderTopWidth: StyleSheet.hairlineWidth,
    gap: 8,
    paddingHorizontal: 16,
    paddingVertical: 10,
  },
  progressHeader: {
    alignItems: 'center',
    flexDirection: 'row',
    justifyContent: 'space-between',
  },
  progressLabel: {
    fontSize: 13,
    fontWeight: '500',
  },
  progressTrack: {
    borderRadius: 2,
    height: 4,
    overflow: 'hidden',
  },
  progressFill: {
    backgroundColor: LinxPalette.accent,
    height: 4,
    transformOrigin: 'left',
    width: '100%',
  },
});
