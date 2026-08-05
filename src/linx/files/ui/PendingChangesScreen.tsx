import React, { useCallback, useEffect, useState } from 'react';
import {
  ActivityIndicator,
  FlatList,
  Pressable,
  StyleSheet,
  Text,
  useColorScheme,
  View,
} from 'react-native';
import type { FilesProposal } from '../contract';
import type { ProposalService } from '../data/ProposalService';
import { LinxPalette, linxColors } from '../../ui/LinxPalette';

export function PendingChangesScreen({ service, onBack, onInvalidated, subscribeToInvalidation }: {
  service: ProposalService;
  onBack(): void;
  onInvalidated(): void;
  subscribeToInvalidation?(listener: () => void | Promise<void>): () => void;
}) {
  const isDark = useColorScheme() === 'dark';
  const colors = linxColors(isDark);
  const [proposals, setProposals] = useState<FilesProposal[]>([]);
  const [loading, setLoading] = useState(true);
  const [activeId, setActiveId] = useState<string>();
  const [message, setMessage] = useState<string>();
  const load = useCallback(async (signal?: AbortSignal) => {
    setLoading(true);
    try {
      setProposals(await service.list(signal));
    } catch (error) {
      if (!signal?.aborted) setMessage(error instanceof Error ? error.message : String(error));
    } finally {
      if (!signal?.aborted) setLoading(false);
    }
  }, [service]);
  useEffect(() => {
    const controller = new AbortController();
    load(controller.signal).catch(() => undefined);
    return () => controller.abort();
  }, [load]);
  useEffect(() => subscribeToInvalidation?.(() => load()), [load, subscribeToInvalidation]);
  const decide = async (proposal: FilesProposal, decision: 'approve' | 'reject') => {
    if (activeId) return;
    setActiveId(proposal.id);
    setMessage(undefined);
    try {
      if (decision === 'approve') {
        const result = await service.approve(proposal);
        setMessage(
          result.status === 'applied'
            ? 'Change approved and applied.'
            : result.status === 'reviewed'
              ? 'Change reviewed; this access provider requires manual application.'
              : `Approval finished with ${result.status}.`,
        );
      } else {
        await service.reject(proposal);
        setMessage('Change rejected. Canonical content was not modified.');
      }
      onInvalidated();
      await load();
    } catch (error) {
      setMessage(error instanceof Error ? error.message : String(error));
    } finally {
      setActiveId(undefined);
    }
  };
  return (
    <View style={[styles.screen, { backgroundColor: colors.background }]}>
      <View style={[styles.header, { borderBottomColor: colors.border }]}>
        <Action label="Back" onPress={onBack} />
        <Text style={[styles.title, { color: colors.text }]}>Pending Changes</Text>
        <Action label="Reload" onPress={() => load().catch(() => undefined)} />
      </View>
      {message ? <Text accessibilityRole="alert" style={[styles.message, { color: colors.text }]}>{message}</Text> : null}
      {loading && proposals.length === 0 ? (
        <View style={styles.center}><ActivityIndicator color={LinxPalette.accent} /></View>
      ) : proposals.length === 0 ? (
        <View style={styles.center}>
          <Text style={[styles.emptyTitle, { color: colors.text }]}>No pending changes</Text>
          <Text style={[styles.emptyDetail, { color: colors.secondaryText }]}>Structured, vocab, source, access, and AI proposals will appear here.</Text>
        </View>
      ) : (
        <FlatList
          contentContainerStyle={styles.list}
          data={proposals}
          keyExtractor={proposal => proposal.id}
          renderItem={({ item }) => (
            <View style={[styles.proposal, { backgroundColor: colors.surface, borderColor: colors.border }]}>
              <Text style={styles.kind}>{labelFor(item)}</Text>
              <Text numberOfLines={2} style={[styles.target, { color: colors.text }]}>{targetFor(item)}</Text>
              <Text style={{ color: colors.secondaryText }}>Sequence {item.sequence} · {new Date(item.createdAt).toLocaleString()}</Text>
              <View style={styles.actions}>
                <Pressable disabled={activeId === item.id} onPress={() => decide(item, 'reject')} style={[styles.button, { borderColor: colors.border }]}>
                  <Text style={{ color: colors.text }}>Reject</Text>
                </Pressable>
                <Pressable disabled={activeId === item.id} onPress={() => decide(item, 'approve')} style={[styles.button, styles.approve]}>
                  {activeId === item.id ? <ActivityIndicator color="#fff" /> : <Text style={styles.approveText}>Approve</Text>}
                </Pressable>
              </View>
            </View>
          )}
        />
      )}
    </View>
  );
}

function Action({ label, onPress }: { label: string; onPress(): void }) {
  return <Pressable accessibilityRole="button" onPress={onPress} style={styles.headerAction}><Text style={styles.action}>{label}</Text></Pressable>;
}
function labelFor(proposal: FilesProposal) {
  switch (proposal.kind) {
    case 'structured-cell-change-proposal': return 'Structured cell';
    case 'vocab-term-proposal': return 'Vocabulary';
    case 'source-update-proposal': return 'Source import';
    case 'access-policy-proposal': return proposal.provider === 'acl' ? 'WAC access' : 'ACP/ACR review only';
    case 'ai-change-proposal': return 'AI change';
  }
}
function targetFor(proposal: FilesProposal) {
  switch (proposal.kind) {
    case 'structured-cell-change-proposal': return `${proposal.subject} · ${proposal.predicate}`;
    case 'vocab-term-proposal': return proposal.termUri;
    case 'source-update-proposal': return proposal.targetResourceUri;
    case 'access-policy-proposal': return proposal.targetPolicyUri;
    case 'ai-change-proposal': return proposal.targetResourceUri;
  }
}
const styles = StyleSheet.create({
  screen: { flex: 1 }, header: { alignItems: 'center', borderBottomWidth: StyleSheet.hairlineWidth, flexDirection: 'row', minHeight: 58, paddingHorizontal: 6 },
  headerAction: { alignItems: 'center', justifyContent: 'center', minHeight: 44, minWidth: 64 }, action: { color: LinxPalette.accent, fontWeight: '700' }, title: { flex: 1, fontSize: 17, fontWeight: '800', textAlign: 'center' },
  message: { padding: 12 }, center: { alignItems: 'center', flex: 1, gap: 8, justifyContent: 'center', padding: 28 }, emptyTitle: { fontSize: 18, fontWeight: '800' },
  emptyDetail: { textAlign: 'center' },
  list: { gap: 10, padding: 12 }, proposal: { borderRadius: 12, borderWidth: StyleSheet.hairlineWidth, padding: 14 }, kind: { color: LinxPalette.accent, fontSize: 12, fontWeight: '800', textTransform: 'uppercase' }, target: { fontSize: 15, fontWeight: '700', marginVertical: 7 },
  actions: { flexDirection: 'row', gap: 10, justifyContent: 'flex-end', marginTop: 14 }, button: { alignItems: 'center', borderRadius: 9, borderWidth: StyleSheet.hairlineWidth, justifyContent: 'center', minHeight: 40, minWidth: 90, paddingHorizontal: 14 }, approve: { backgroundColor: LinxPalette.accent, borderColor: LinxPalette.accent }, approveText: { color: '#fff', fontWeight: '800' },
});
