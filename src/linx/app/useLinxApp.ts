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
  ApprovalSubscriptionService,
  FavoriteService,
  FilesScopeService,
  FilesSceneStore,
  ProposalService,
  SidecarService,
  SourceImportService,
  PodFileRepository,
  StructuredResourceService,
  StructuredViewStateStore,
} from '../files/data';
import {
  isFilesUriWithinStorage,
  normalizeChatFilesEntryScope,
  normalizeFilesContainerUri,
} from '../files/contract';
import { podFileTransfer } from '../files/native/PodFileTransfer';
import {
  type FilesExperienceState,
  useFilesExperience,
} from '../files/state';
import { PodClient } from '../pod/client';
import { PodChatRepository } from '../pod/repository';

export interface LinxAppState {
  chat: LinxChatAppState;
  files: FilesExperienceState;
  podRoot: string | null;
  filesWorkflows: {
    proposals: ProposalService;
    structured: StructuredResourceService;
    viewStateStore: StructuredViewStateStore;
    sourceImport: SourceImportService;
    sidecars: SidecarService;
    approvalSubscription: ApprovalSubscriptionService;
  } | null;
  removeTemporaryFile(localUri: string): Promise<void>;
}

/**
 * Owns the authenticated app services once so Chat and Files share a single
 * session, token refresh path, Pod client, and logout boundary.
 */
export function useLinxApp(): LinxAppState {
  const structuredViewStateStore = useMemo(() => new StructuredViewStateStore(), []);
  const filesSceneStore = useMemo(() => new FilesSceneStore(), []);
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
    () => chatController.session?.selectedPodRootUri ?? null,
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
    const repository = new PodFileRepository({
      podRootUrl: podRoot,
      transport: new AuthenticatedFilePodTransport(
        services.podClient,
        podRoot,
      ),
      transfer,
    });
    const proposalService = new ProposalService(
      repository,
      services.podClient,
      chatController.session?.webId ?? '',
    );
    return {
      transfer,
      repository,
      scopeService: new FilesScopeService(repository),
      favoriteService: new FavoriteService(repository, services.podClient),
      proposals: proposalService,
      sourceImport: new SourceImportService(
        repository,
        services.podClient,
        proposalService,
      ),
      sidecars: new SidecarService(
        repository,
        services.podClient,
        proposalService,
      ),
      approvalSubscription: new ApprovalSubscriptionService(
        podRoot,
        services.podClient,
      ),
      structured: new StructuredResourceService(repository, proposalService),
    };
  }, [chatController.session?.webId, podRoot, services]);

  const workspaceContainerUri = useMemo(() => {
    if (!podRoot) return null;
    const candidate = chatController.selectedThread?.workspace;
    if (!candidate) return null;
    const normalized = normalizeFilesContainerUri(candidate);
    return normalized && isFilesUriWithinStorage(normalized, podRoot)
      ? normalized
      : null;
  }, [chatController.selectedThread?.workspace, podRoot]);

  const chatFilesScope = useMemo(() => {
    if (!podRoot) return null;
    const scope = normalizeChatFilesEntryScope({
      podRootUri: podRoot,
      workspaceUri: workspaceContainerUri ?? podRoot,
      attachmentUris: [],
      runtimeArtifactUris: [],
    });
    return scope.kind === 'chat-files' ? scope : null;
  }, [podRoot, workspaceContainerUri]);

  const logoutRef = useRef<() => Promise<void>>(chatController.logout);
  const handleFilesAuthExpired = useCallback(
    () => logoutRef.current(),
    [],
  );
  const files = useFilesExperience({
    repository: fileServices?.repository ?? null,
    session: chatController.session,
    podRoot,
    scopeService: fileServices?.scopeService ?? null,
    workspaceContainerUri,
    chatFilesScope,
    favoriteService: fileServices?.favoriteService ?? null,
    sceneStore: filesSceneStore,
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
    filesWorkflows: fileServices ? {
      proposals: fileServices.proposals,
      structured: fileServices.structured,
      viewStateStore: structuredViewStateStore,
      sourceImport: fileServices.sourceImport,
      sidecars: fileServices.sidecars,
      approvalSubscription: fileServices.approvalSubscription,
    } : null,
    removeTemporaryFile,
  };
}
