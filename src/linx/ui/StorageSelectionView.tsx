import React from 'react';
import {
  Pressable,
  ScrollView,
  StyleSheet,
  Text,
  useColorScheme,
  View,
} from 'react-native';
import { LinxPalette, linxColors } from './LinxPalette';

export function StorageSelectionView({
  candidates,
  errorMessage,
  onSelect,
  onRetry,
  onLogout,
}: {
  candidates: string[];
  errorMessage?: string;
  onSelect(uri: string): void;
  onRetry(): void;
  onLogout(): void;
}) {
  const colors = linxColors(useColorScheme() === 'dark');
  return (
    <ScrollView
      contentContainerStyle={[styles.container, { backgroundColor: colors.background }]}
      testID="storage-selection-view">
      <Text style={[styles.title, { color: colors.text }]}>请选择存储空间</Text>
      <Text style={[styles.subtitle, { color: colors.secondaryText }]}>Files 与 Chat 会使用同一个 WebID 明确声明的 Solid storage。</Text>
      {errorMessage ? (
        <Text accessibilityRole="alert" style={styles.error}>{errorMessage}</Text>
      ) : null}
      <View style={styles.list}>
        {candidates.map(uri => (
          <Pressable
            accessibilityRole="button"
            key={uri}
            onPress={() => onSelect(uri)}
            style={({ pressed }) => [
              styles.candidate,
              {
                backgroundColor: pressed ? colors.selected : colors.surface,
                borderColor: colors.border,
              },
            ]}>
            <Text selectable style={[styles.candidateText, { color: colors.text }]}>{uri}</Text>
          </Pressable>
        ))}
      </View>
      <View style={styles.actions}>
        <Pressable accessibilityRole="button" onPress={onRetry} style={styles.secondaryButton}>
          <Text style={styles.secondaryText}>重新读取 WebID</Text>
        </Pressable>
        <Pressable accessibilityRole="button" onPress={onLogout} style={styles.secondaryButton}>
          <Text style={styles.secondaryText}>退出登录</Text>
        </Pressable>
      </View>
    </ScrollView>
  );
}

const styles = StyleSheet.create({
  container: { flexGrow: 1, gap: 16, justifyContent: 'center', padding: 24 },
  title: { fontSize: 30, fontWeight: '800' },
  subtitle: { fontSize: 15, lineHeight: 22 },
  error: { color: LinxPalette.warning, fontSize: 14, lineHeight: 20 },
  list: { gap: 10 },
  candidate: { borderRadius: 14, borderWidth: 1, minHeight: 54, padding: 14 },
  candidateText: { fontSize: 14, fontWeight: '600' },
  actions: { flexDirection: 'row', gap: 12 },
  secondaryButton: { minHeight: 44, justifyContent: 'center', paddingHorizontal: 4 },
  secondaryText: { color: LinxPalette.accent, fontSize: 14, fontWeight: '700' },
});
