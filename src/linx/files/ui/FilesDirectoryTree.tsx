import React, {useEffect, useMemo, useRef, useState} from 'react';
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
import type {PodFileEntry} from '../domain';
import type {FilesExperienceState} from '../state';
import {LinxPalette, linxColors} from '../../ui/LinxPalette';

interface TreeRoot {
  uri: string;
  title: string;
  mark: string;
}

export function FilesDirectoryTree({
  experience,
  onNavigate,
}: {
  experience: FilesExperienceState;
  onNavigate?(): void;
}) {
  const isDark = useColorScheme() === 'dark';
  const colors = linxColors(isDark);
  const [query, setQuery] = useState('');
  const [expanded, setExpanded] = useState<Set<string>>(new Set());
  const [children, setChildren] = useState<Map<string, PodFileEntry[]>>(new Map());
  const [loading, setLoading] = useState<Set<string>>(new Set());
  const [errors, setErrors] = useState<Map<string, string>>(new Map());
  const controllers = useRef(new Map<string, AbortController>());
  const roots = useMemo(
    () => treeRoots(experience.podRoot, experience.workspaceContainerUri),
    [experience.podRoot, experience.workspaceContainerUri],
  );

  useEffect(() => {
    const active = controllers.current;
    return () => {
      for (const controller of active.values()) controller.abort();
      active.clear();
    };
  }, []);

  useEffect(() => {
    for (const controller of controllers.current.values()) controller.abort();
    controllers.current.clear();
    setExpanded(new Set());
    setChildren(new Map());
    setLoading(new Set());
    setErrors(new Map());
  }, [experience.podRoot]);

  const load = async (uri: string) => {
    if (children.has(uri) || loading.has(uri)) return;
    const controller = new AbortController();
    controllers.current.set(uri, controller);
    setLoading(current => new Set(current).add(uri));
    setErrors(current => {
      const next = new Map(current);
      next.delete(uri);
      return next;
    });
    try {
      const result = await experience.listFolders(uri, controller.signal);
      if (!controller.signal.aborted) {
        setChildren(current => new Map(current).set(uri, result));
      }
    } catch (value) {
      if (!controller.signal.aborted) {
        setErrors(current => new Map(current).set(
          uri,
          value instanceof Error ? value.message : String(value),
        ));
      }
    } finally {
      controllers.current.delete(uri);
      if (!controller.signal.aborted) {
        setLoading(current => {
          const next = new Set(current);
          next.delete(uri);
          return next;
        });
      }
    }
  };

  const toggle = (uri: string) => {
    const willExpand = !expanded.has(uri);
    setExpanded(current => {
      const next = new Set(current);
      willExpand ? next.add(uri) : next.delete(uri);
      return next;
    });
    if (willExpand) load(uri).catch(() => undefined);
  };

  const normalizedQuery = query.trim().toLocaleLowerCase();
  const visibleRoots = normalizedQuery
    ? roots.filter(root =>
        root.title.toLocaleLowerCase().includes(normalizedQuery) ||
        descendants(root.uri, children).some(entry =>
          entry.name.toLocaleLowerCase().includes(normalizedQuery)),
      )
    : roots;

  return (
    <View style={[styles.tree, {backgroundColor: colors.backgroundAlt}]}>
      <TextInput
        accessibilityLabel="Search loaded folders"
        autoCapitalize="none"
        autoCorrect={false}
        onChangeText={setQuery}
        placeholder="Search loaded folders"
        placeholderTextColor={colors.tertiaryText}
        style={[styles.search, {backgroundColor: colors.input, borderColor: colors.border, color: colors.text}]}
        value={query}
      />
      <ScrollView contentContainerStyle={styles.treeContent}>
        {visibleRoots.map(root => (
          <TreeBranch
            childrenByUri={children}
            colors={colors}
            currentUri={experience.currentContainerUrl}
            depth={0}
            entry={{id: root.uri, url: root.uri, name: root.title, kind: 'container'}}
            errorByUri={errors}
            expanded={expanded}
            key={root.uri}
            loading={loading}
            mark={root.mark}
            onNavigate={uri => {
              experience.goToContainer(uri);
              onNavigate?.();
            }}
            onToggle={toggle}
            query={normalizedQuery}
          />
        ))}
        {visibleRoots.length === 0 ? (
          <Text style={[styles.empty, {color: colors.secondaryText}]}>No loaded folder matches this search.</Text>
        ) : null}
      </ScrollView>
    </View>
  );
}

export function FilesTreeDrawer({
  experience,
  visible,
  onClose,
}: {
  experience: FilesExperienceState;
  visible: boolean;
  onClose(): void;
}) {
  const isDark = useColorScheme() === 'dark';
  const colors = linxColors(isDark);
  return (
    <Modal
      animationType="slide"
      onRequestClose={onClose}
      presentationStyle="pageSheet"
      visible={visible}>
      <SafeAreaView style={[styles.drawer, {backgroundColor: colors.backgroundAlt}]}>
        <View style={[styles.drawerHeader, {borderBottomColor: colors.border}]}>
          <Text style={[styles.drawerTitle, {color: colors.text}]}>Explorer</Text>
          <Pressable accessibilityRole="button" onPress={onClose}>
            <Text style={styles.done}>Done</Text>
          </Pressable>
        </View>
        <FilesDirectoryTree experience={experience} onNavigate={onClose} />
      </SafeAreaView>
    </Modal>
  );
}

function TreeBranch({
  entry,
  depth,
  mark,
  query,
  expanded,
  loading,
  childrenByUri,
  errorByUri,
  currentUri,
  colors,
  onToggle,
  onNavigate,
}: {
  entry: PodFileEntry;
  depth: number;
  mark?: string;
  query: string;
  expanded: ReadonlySet<string>;
  loading: ReadonlySet<string>;
  childrenByUri: ReadonlyMap<string, PodFileEntry[]>;
  errorByUri: ReadonlyMap<string, string>;
  currentUri: string | null;
  colors: ReturnType<typeof linxColors>;
  onToggle(uri: string): void;
  onNavigate(uri: string): void;
}) {
  const isExpanded = expanded.has(entry.url);
  const childEntries = childrenByUri.get(entry.url) ?? [];
  const matchingChildren = query
    ? childEntries.filter(child =>
        child.name.toLocaleLowerCase().includes(query) ||
        descendants(child.url, childrenByUri).some(value =>
          value.name.toLocaleLowerCase().includes(query)),
      )
    : childEntries;
  const showChildren = isExpanded || query.length > 0;
  return (
    <View>
      <View
        style={[
          styles.treeRow,
          {paddingLeft: 8 + depth * 16},
          currentUri === entry.url ? {backgroundColor: colors.selected} : null,
        ]}>
        <Pressable
          accessibilityLabel={`${isExpanded ? 'Collapse' : 'Expand'} ${entry.name}`}
          accessibilityRole="button"
          onPress={() => onToggle(entry.url)}
          style={styles.expand}>
          {loading.has(entry.url) ? (
            <ActivityIndicator color={LinxPalette.accent} size="small" />
          ) : (
            <Text style={{color: colors.secondaryText}}>{isExpanded ? '⌄' : '›'}</Text>
          )}
        </Pressable>
        <Pressable
          accessibilityRole="button"
          onPress={() => onNavigate(entry.url)}
          style={styles.treeLabel}>
          <Text style={styles.treeMark}>{mark ?? '📁'}</Text>
          <Text numberOfLines={1} style={[styles.treeLabelText, {color: colors.text}]}>{entry.name}</Text>
        </Pressable>
      </View>
      {errorByUri.has(entry.url) && isExpanded ? (
        <Pressable onPress={() => onToggle(entry.url)} style={{paddingLeft: 44 + depth * 16}}>
          <Text numberOfLines={2} style={[styles.error, {color: LinxPalette.warning}]}>
            {errorByUri.get(entry.url)} · tap to retry
          </Text>
        </Pressable>
      ) : null}
      {showChildren ? matchingChildren.map(child => (
        <TreeBranch
          childrenByUri={childrenByUri}
          colors={colors}
          currentUri={currentUri}
          depth={depth + 1}
          entry={child}
          errorByUri={errorByUri}
          expanded={expanded}
          key={child.url}
          loading={loading}
          onNavigate={onNavigate}
          onToggle={onToggle}
          query={query}
        />
      )) : null}
    </View>
  );
}

function treeRoots(podRoot: string | null, workspaceUri: string | null): TreeRoot[] {
  if (!podRoot) return [];
  const values: TreeRoot[] = [
    {uri: podRoot, title: 'Pod', mark: '◉'},
    {uri: new URL('agents/', podRoot).href, title: 'Agents', mark: '◌'},
    {uri: new URL('workspaces/', podRoot).href, title: 'Workspaces', mark: '▦'},
    {uri: new URL('repositories/', podRoot).href, title: 'Repositories', mark: '◇'},
  ];
  if (workspaceUri && !values.some(value => value.uri === workspaceUri)) {
    values.push({uri: workspaceUri, title: 'Current Workspace', mark: '▣'});
  }
  return values;
}

function descendants(
  uri: string,
  children: ReadonlyMap<string, PodFileEntry[]>,
): PodFileEntry[] {
  const result: PodFileEntry[] = [];
  const pending = [...(children.get(uri) ?? [])];
  const seen = new Set<string>();
  while (pending.length > 0) {
    const entry = pending.shift()!;
    if (seen.has(entry.url)) continue;
    seen.add(entry.url);
    result.push(entry);
    pending.push(...(children.get(entry.url) ?? []));
  }
  return result;
}

const styles = StyleSheet.create({
  tree: {flex: 1},
  treeContent: {paddingBottom: 24, paddingHorizontal: 8},
  search: {borderRadius: 9, borderWidth: StyleSheet.hairlineWidth, margin: 12, minHeight: 42, paddingHorizontal: 12},
  treeRow: {alignItems: 'center', borderRadius: 8, flexDirection: 'row', minHeight: 42},
  expand: {alignItems: 'center', justifyContent: 'center', minHeight: 40, width: 34},
  treeLabel: {alignItems: 'center', flex: 1, flexDirection: 'row', gap: 8, minHeight: 42, paddingRight: 8},
  treeLabelText: {flex: 1},
  treeMark: {fontSize: 15, width: 20},
  error: {fontSize: 11, lineHeight: 15, paddingBottom: 6, paddingRight: 12},
  empty: {padding: 20, textAlign: 'center'},
  drawer: {flex: 1},
  drawerHeader: {alignItems: 'center', borderBottomWidth: StyleSheet.hairlineWidth, flexDirection: 'row', minHeight: 52, paddingHorizontal: 16},
  drawerTitle: {flex: 1, fontSize: 18, fontWeight: '700'},
  done: {color: LinxPalette.accent, fontSize: 15, fontWeight: '700'},
});
