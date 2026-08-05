import React from 'react';
import {
  StatusBar,
  StyleSheet,
  Text,
  useColorScheme,
  View,
} from 'react-native';
import {
  SafeAreaProvider,
  SafeAreaView,
} from 'react-native-safe-area-context';
import {GestureHandlerRootView} from 'react-native-gesture-handler';
import { AppNavigator, RestoringView } from './src/linx/app/AppNavigator';
import { useLinxApp } from './src/linx/app';
import { LoginView } from './src/linx/ui/LoginView';
import { StorageSelectionView } from './src/linx/ui/StorageSelectionView';

function App() {
  const isDarkMode = useColorScheme() === 'dark';

  return (
    <GestureHandlerRootView style={styles.root}>
      <SafeAreaProvider>
        <StatusBar barStyle={isDarkMode ? 'light-content' : 'dark-content'} />
        <AppContent />
      </SafeAreaProvider>
    </GestureHandlerRootView>
  );
}

function AppContent() {
  const app = useLinxApp();
  const chat = app.chat;

  if (chat.phase === 'restoring') {
    return <RestoringView />;
  }

  if (chat.phase === 'unauthenticated' || chat.phase === 'authenticating') {
    return (
      <SafeAreaView style={styles.safeArea}>
        <LoginView
          errorMessage={chat.errorMessage}
          isBusy={chat.phase === 'authenticating'}
          onLogin={() => {
            chat.login().catch(() => undefined);
          }}
        />
      </SafeAreaView>
    );
  }

  if (chat.phase === 'selecting-storage') {
    return (
      <SafeAreaView style={styles.safeArea}>
        <StorageSelectionView
          candidates={chat.storageCandidates}
          errorMessage={chat.errorMessage}
          onLogout={() => { chat.logout().catch(() => undefined); }}
          onRetry={() => { chat.retry().catch(() => undefined); }}
          onSelect={uri => { chat.selectStorage(uri).catch(() => undefined); }}
        />
      </SafeAreaView>
    );
  }

  if (chat.phase === 'error' && !chat.session) {
    return (
      <SafeAreaView style={styles.safeArea}>
        <View style={styles.errorScreen}>
          <Text accessibilityRole="alert" style={styles.errorText}>
            {chat.errorMessage ?? 'LinX failed to start.'}
          </Text>
          <Text
            onPress={() => {
              chat.retry().catch(() => undefined);
            }}
            style={styles.retryText}>
            Retry
          </Text>
        </View>
      </SafeAreaView>
    );
  }

  return <AppNavigator app={app} />;
}

const styles = StyleSheet.create({
  root: {
    flex: 1,
  },
  safeArea: {
    flex: 1,
  },
  errorScreen: {
    alignItems: 'center',
    flex: 1,
    gap: 16,
    justifyContent: 'center',
    padding: 24,
  },
  errorText: {
    color: '#b42318',
    fontSize: 15,
    lineHeight: 21,
    textAlign: 'center',
  },
  retryText: {
    color: '#0d6b5f',
    fontSize: 16,
    fontWeight: '800',
  },
});

export default App;
