import React, { useCallback } from 'react';
import {
  ActivityIndicator,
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
  pickUploadCandidates,
  previewCachedFile,
} from '../files/platform/documentActions';
import {
  FileDetailScreen,
  FilesBrowserScreen,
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

  return (
    <FilesBrowserScreen
      experience={app.files}
      onOpenFile={entry =>
        navigation.navigate('FileDetail', { entryUrl: entry.url })
      }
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
                onBack={navigation.goBack}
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
