import {
  useCallback,
  useEffect,
  useMemo,
  useRef,
} from 'react';
import { LinxAuthController } from '../auth/oidc';
import {
  type LinxChatAppState,
  useLinxChatApp,
} from '../chat/useLinxChatApp';
import {
  AuthenticatedFilePodTransport,
  AuthenticatedPodFileTransfer,
  PodFileRepository,
} from '../files/data';
import { podFileTransfer } from '../files/native/PodFileTransfer';
import {
  type FilesExperienceState,
  useFilesExperience,
} from '../files/state';
import { PodClient } from '../pod/client';
import { resolvePodBaseUrl } from '../pod/paths';
import { PodChatRepository } from '../pod/repository';

export interface LinxAppState {
  chat: LinxChatAppState;
  files: FilesExperienceState;
  podRoot: string | null;
  removeTemporaryFile(localUri: string): Promise<void>;
}

/**
 * Owns the authenticated app services once so Chat and Files share a single
 * session, token refresh path, Pod client, and logout boundary.
 */
export function useLinxApp(): LinxAppState {
  const services = useMemo(() => {
    const authController = new LinxAuthController();
    const podClient = new PodClient(authController);
    return {
      authController,
      podClient,
      chatRepository: new PodChatRepository(podClient),
    };
  }, []);

  const chatController = useLinxChatApp({
    authController: services.authController,
    repository: services.chatRepository,
  });
  const podRoot = useMemo(
    () =>
      chatController.session
        ? resolvePodBaseUrl(chatController.session.webId)
        : null,
    [chatController.session],
  );
  const fileServices = useMemo(() => {
    if (!podRoot) {
      return null;
    }
    const transfer = new AuthenticatedPodFileTransfer(
      services.authController,
      podRoot,
    );
    return {
      transfer,
      repository: new PodFileRepository({
        podRootUrl: podRoot,
        transport: new AuthenticatedFilePodTransport(
          services.podClient,
          podRoot,
        ),
        transfer,
      }),
    };
  }, [podRoot, services]);

  const logoutRef = useRef<() => Promise<void>>(chatController.logout);
  const handleFilesAuthExpired = useCallback(
    () => logoutRef.current(),
    [],
  );
  const files = useFilesExperience({
    repository: fileServices?.repository ?? null,
    session: chatController.session,
    podRoot,
    onAuthExpired: handleFilesAuthExpired,
  });
  const resetFiles = files.reset;
  const cancelChatSend = chatController.cancelSend;
  const logoutChat = chatController.logout;

  const logout = useCallback(async () => {
    cancelChatSend();
    services.podClient.cancelAllRequests();
    resetFiles();
    await podFileTransfer.clearTemporaryFiles().catch(() => undefined);
    await logoutChat();
  }, [cancelChatSend, logoutChat, resetFiles, services]);
  logoutRef.current = logout;

  const previousSessionRef = useRef(chatController.session);
  useEffect(() => {
    if (previousSessionRef.current && !chatController.session) {
      podFileTransfer.clearTemporaryFiles().catch(() => undefined);
    }
    previousSessionRef.current = chatController.session;
  }, [chatController.session]);

  useEffect(() => {
    podFileTransfer.clearTemporaryFiles().catch(() => undefined);
    return () => {
      services.podClient.cancelAllRequests();
      podFileTransfer.clearTemporaryFiles().catch(() => undefined);
    };
  }, [services]);

  const removeTemporaryFile = useCallback(async (localUri: string) => {
    await podFileTransfer.removeTemporaryFile(localUri);
  }, []);

  const chat = useMemo(
    () => ({ ...chatController, logout }),
    [chatController, logout],
  );

  return {
    chat,
    files,
    podRoot,
    removeTemporaryFile,
  };
}
