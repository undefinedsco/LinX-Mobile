import React, { useCallback, useEffect, useState } from 'react';
import {
  ActivityIndicator,
  AppState,
  type AppStateStatus,
  BackHandler,
  StyleSheet,
  Text,
  useColorScheme,
  View,
} from 'react-native';
import {
  DarkTheme,
  DefaultTheme,
  NavigationContainer,
  useFocusEffect,
  useIsFocused,
} from '@react-navigation/native';
import { createBottomTabNavigator } from '@react-navigation/bottom-tabs';
import {
  createNativeStackNavigator,
  type NativeStackScreenProps,
} from '@react-navigation/native-stack';
import { SafeAreaView } from 'react-native-safe-area-context';
import type { LinxAppState } from './useLinxApp';
import { filesCopy } from '../files/copy';
import {
  DocumentActionCancelledError,
  exportCachedFile,
  pickUploadDirectoryCandidates,
  pickUploadCandidates,
  previewCachedFile,
  releaseUploadCandidateAccess,
} from '../files/platform/documentActions';
import {
  FileDetailScreen,
  FilesBrowserScreen,
  PendingChangesScreen,
  StructuredResourceScreen,
  TextEditorScreen,
  type FilesStackParamList,
} from '../files/ui';
import type { PodFileEntry } from '../files/domain';
import { ChatScreen } from '../ui/ChatScreen';
import { LinxPalette, linxColors } from '../ui/LinxPalette';

type RootTabsParamList = {
  Chat: undefined;
  Files: undefined;
};

const Tabs = createBottomTabNavigator<RootTabsParamList>();
const FilesStack = createNativeStackNavigator<FilesStackParamList>();

function FilesBrowserRoute({
  app,
  navigation,
}: {
  app: LinxAppState;
  navigation: NativeStackScreenProps<
    FilesStackParamList,
    'FilesBrowser'
  >['navigation'];
}) {
  const goBack = app.files.goBack;
  useFocusEffect(
    useCallback(() => {
      const subscription = BackHandler.addEventListener(
        'hardwareBackPress',
        goBack,
      );
      return () => subscription.remove();
    }, [goBack]),
  );
  useEffect(() => {
    const target = app.files.restoredSceneTarget;
    if (!target || app.files.loadState !== 'loaded') return;
    if (target.resourceUri) {
      const entry = app.files.entryForUrl(target.resourceUri);
      if (entry) {
        navigation.navigate(
          entry.openMode === 'structured-data-table' ||
          entry.openMode === 'locked-vocab-table'
            ? 'StructuredResource'
            : 'FileDetail',
          {entryUrl: entry.url} as never,
        );
      }
    }
    app.files.consumeRestoredSceneTarget();
  }, [
    app.files,
    app.files.loadState,
    app.files.restoredSceneTarget,
    navigation,
  ]);

  return (
    <FilesBrowserScreen
      experience={app.files}
      onOpenFile={entry => {
        app.files.setSceneResourceUrl(entry.url);
        navigation.navigate(
          entry.openMode === 'structured-data-table' || entry.openMode === 'locked-vocab-table'
            ? 'StructuredResource'
            : 'FileDetail',
          { entryUrl: entry.url } as never,
        );
      }}
      onOpenPendingChanges={app.filesWorkflows
        ? () => navigation.navigate('PendingChanges')
        : undefined}
      sidecarService={app.filesWorkflows?.sidecars}
      onAccessRequestStaged={() => {
        app.files.refresh().catch(() => undefined);
      }}
      onImportSource={app.filesWorkflows
        ? async input => {
            const result = await app.filesWorkflows!.sourceImport.importSource(input);
            await app.files.refresh();
            return result;
          }
        : undefined}
      onPickUploadFiles={async () => {
        try {
          return await pickUploadCandidates();
        } catch (error) {
          if (error instanceof DocumentActionCancelledError) {
            return [];
          }
          throw error;
        }
      }}
      onPickUploadDirectory={async () => {
        try {
          return await pickUploadDirectoryCandidates();
        } catch (error) {
          if (error instanceof DocumentActionCancelledError) return [];
          throw error;
        }
      }}
      onReleaseUploadAccess={releaseUploadCandidateAccess}
    />
  );
}

function MissingFile({
  onBack,
}: {
  onBack(): void;
}) {
  const isDark = useColorScheme() === 'dark';
  const colors = linxColors(isDark);
  return (
    <View style={[styles.missing, { backgroundColor: colors.background }]}>
      <Text accessibilityRole="alert" style={{ color: colors.text }}>
        {filesCopy.missingFile}
      </Text>
      <Text
        accessibilityRole="button"
        onPress={onBack}
        style={styles.missingAction}>
        {filesCopy.backToFiles}
      </Text>
    </View>
  );
}

function FilesNavigator({
  app,
}: {
  app: LinxAppState;
}) {
  const isFocused = useIsFocused();
  const [appState, setAppState] = useState<AppStateStatus>(AppState.currentState);
  const approvalSubscription = app.filesWorkflows?.approvalSubscription;
  const refreshFiles = app.files.refresh;
  useEffect(() => {
    const subscription = AppState.addEventListener('change', setAppState);
    return () => subscription.remove();
  }, []);
  useEffect(() => {
    if (!approvalSubscription || !isFocused || appState !== 'active') return;
    return approvalSubscription.acquire(refreshFiles);
  }, [approvalSubscription, appState, isFocused, refreshFiles]);

  const exportAndRelease = useCallback(
    async (
      entry: PodFileEntry,
      localUri: string,
    ) => {
      try {
        await exportCachedFile(localUri, entry);
      } finally {
        await app.removeTemporaryFile(localUri).catch(() => undefined);
      }
    },
    [app],
  );

  return (
    <SafeAreaView edges={['top']} style={styles.safeArea}>
      <FilesStack.Navigator
        initialRouteName="FilesBrowser"
        screenOptions={{
          animation: 'slide_from_right',
          headerShown: false,
          gestureEnabled: true,
        }}>
        <FilesStack.Screen name="FilesBrowser">
          {({
            navigation,
          }: NativeStackScreenProps<
            FilesStackParamList,
            'FilesBrowser'
          >) => <FilesBrowserRoute app={app} navigation={navigation} />}
        </FilesStack.Screen>
        <FilesStack.Screen name="FileDetail">
          {({
            navigation,
            route,
          }: NativeStackScreenProps<
            FilesStackParamList,
            'FileDetail'
          >) => {
            const entry = app.files.entryForUrl(route.params.entryUrl);
            if (!entry) {
              return <MissingFile onBack={navigation.goBack} />;
            }
            return (
              <FileDetailScreen
                entry={entry}
                experience={app.files}
                onBack={() => {
                  app.files.setSceneResourceUrl();
                  navigation.goBack();
                }}
                onEdit={selected =>
                  navigation.navigate('TextEditor', {
                    entryUrl: selected.url,
                  })
                }
                onExport={(selected, localUri) =>
                  exportAndRelease(selected, localUri)
                }
                onPreview={(selected, localUri) =>
                  previewCachedFile(localUri, selected)
                }
              />
            );
          }}
        </FilesStack.Screen>
        <FilesStack.Screen name="StructuredResource">
          {({
            navigation,
            route,
          }: NativeStackScreenProps<FilesStackParamList, 'StructuredResource'>) => {
            const entry = app.files.entryForUrl(route.params.entryUrl);
            const workflows = app.filesWorkflows;
            const webId = app.chat.session?.webId;
            if (!entry || !workflows || !webId) {
              return <MissingFile onBack={navigation.goBack} />;
            }
            return (
              <StructuredResourceScreen
                entry={entry}
                onBack={() => {
                  app.files.setSceneResourceUrl();
                  navigation.goBack();
                }}
                service={workflows.structured}
                viewStateStore={workflows.viewStateStore}
                webId={webId}
              />
            );
          }}
        </FilesStack.Screen>
        <FilesStack.Screen name="PendingChanges">
          {({ navigation }: NativeStackScreenProps<FilesStackParamList, 'PendingChanges'>) => {
            const workflows = app.filesWorkflows;
            if (!workflows) return <MissingFile onBack={navigation.goBack} />;
            return (
              <PendingChangesScreen
                onBack={navigation.goBack}
                onInvalidated={() => {
                  workflows.approvalSubscription.invalidateNow();
                  app.files.refresh().catch(() => undefined);
                }}
                service={workflows.proposals}
                subscribeToInvalidation={listener =>
                  workflows.approvalSubscription.acquire(listener)}
              />
            );
          }}
        </FilesStack.Screen>
        <FilesStack.Screen
          name="TextEditor"
          options={{ gestureEnabled: false }}>
          {({
            navigation,
            route,
          }: NativeStackScreenProps<
            FilesStackParamList,
            'TextEditor'
          >) => {
            const entry = app.files.entryForUrl(route.params.entryUrl);
            if (!entry) {
              return <MissingFile onBack={navigation.goBack} />;
            }
            return (
              <TextEditorScreen
                entry={entry}
                experience={app.files}
                onClose={navigation.goBack}
                onSaved={() => {
                  app.files.refresh().catch(() => undefined);
                }}
              />
            );
          }}
        </FilesStack.Screen>
      </FilesStack.Navigator>
    </SafeAreaView>
  );
}

export function AppNavigator({
  app,
}: {
  app: LinxAppState;
}) {
  const isDark = useColorScheme() === 'dark';
  const colors = linxColors(isDark);
  const baseTheme = isDark ? DarkTheme : DefaultTheme;
  const navigationTheme = {
    ...baseTheme,
    colors: {
      ...baseTheme.colors,
      background: colors.background,
      border: colors.border,
      card: colors.backgroundAlt,
      primary: LinxPalette.accent,
      text: colors.text,
    },
  };

  return (
    <NavigationContainer theme={navigationTheme}>
      <Tabs.Navigator
        initialRouteName="Chat"
        screenOptions={{
          headerShown: false,
          tabBarActiveTintColor: LinxPalette.accent,
          tabBarInactiveTintColor: colors.secondaryText,
          tabBarStyle: {
            backgroundColor: colors.backgroundAlt,
            borderTopColor: colors.border,
          },
        }}>
        <Tabs.Screen name="Chat">
          {() => (
            <SafeAreaView edges={['top']} style={styles.safeArea}>
              <ChatScreen {...app.chat} />
            </SafeAreaView>
          )}
        </Tabs.Screen>
        <Tabs.Screen name="Files">
          {() => <FilesNavigator app={app} />}
        </Tabs.Screen>
      </Tabs.Navigator>
    </NavigationContainer>
  );
}

export function RestoringView() {
  return (
    <View style={styles.missing}>
      <ActivityIndicator />
    </View>
  );
}

const styles = StyleSheet.create({
  safeArea: {
    flex: 1,
  },
  missing: {
    alignItems: 'center',
    flex: 1,
    gap: 16,
    justifyContent: 'center',
    padding: 24,
  },
  missingAction: {
    color: LinxPalette.accent,
    fontSize: 15,
    fontWeight: '700',
  },
});
