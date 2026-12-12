import React, { useEffect, useMemo, useRef, useState } from 'react';
import {
  Modal,
  Pressable,
  ScrollView,
  StyleSheet,
  Text,
  TextInput,
  View,
} from 'react-native';
import {
  CHAT_MAX_ATTACHMENTS,
  CHAT_MAX_LENGTH,
  chatDateLabel,
  clampDraft,
  composerCanSend,
  displayMessageText,
  parseChatContent,
  parseInlineMarkdown,
} from './model';
import type { ChatAttachment, ChatDictationState, ChatItem, ChatVoiceState } from './model';

export type ChatScreenProps = {
  items: readonly ChatItem[];
  attachments: readonly ChatAttachment[];
  draft: string;
  voiceState: ChatVoiceState;
  dictationState: ChatDictationState;
  onAction: (action: string, payload?: Record<string, unknown>) => void;
};

const action = {
  changeDraft: 'draft.change',
  send: 'send',
  addAttachment: 'attachment.add',
  removeAttachment: 'attachment.remove',
  clearHistory: 'history.clear',
  toggleVoice: 'voice.toggle',
  toggleDictation: 'dictation.toggle',
  previewMarkcut: 'preview.markcut',
  previewMermaid: 'preview.mermaid',
} as const;

export function ChatScreen({
  items,
  attachments,
  draft,
  voiceState,
  dictationState,
  onAction,
}: ChatScreenProps) {
  const [localDraft, setLocalDraft] = useState(draft);
  const [clearVisible, setClearVisible] = useState(false);
  const [addVisible, setAddVisible] = useState(false);
  const [submitting, setSubmitting] = useState(false);
  const draftRef = useRef(draft);
  const sendPending = useRef(false);
  const scroll = useRef<ScrollView>(null);
  const attachmentKey = useMemo(() => attachments.map(({ id }) => id).join('\u0000'), [attachments]);

  useEffect(() => {
    draftRef.current = draft;
    setLocalDraft(draft);
    sendPending.current = false;
    setSubmitting(false);
  }, [draft]);
  useEffect(() => {
    sendPending.current = false;
    setSubmitting(false);
  }, [attachmentKey]);
  useEffect(() => {
    if (items.length) scroll.current?.scrollToEnd({ animated: true });
  }, [items.length]);

  const voiceBusy = voiceState.phase === 'starting' || voiceState.phase === 'listening' ||
    voiceState.phase === 'thinking' || voiceState.phase === 'speaking';
  const dictationBusy = dictationState.phase === 'starting' || dictationState.phase === 'recording';
  const canSend = composerCanSend(localDraft, attachments.length) &&
    Array.from(localDraft).length <= CHAT_MAX_LENGTH && !submitting;

  function updateDraft(value: string) {
    const next = clampDraft(value);
    draftRef.current = next;
    setLocalDraft(next);
    onAction(action.changeDraft, { draft: next });
  }

  function send() {
    const currentDraft = draftRef.current;
    if (!composerCanSend(currentDraft, attachments.length) ||
        Array.from(currentDraft).length > CHAT_MAX_LENGTH || sendPending.current) return;
    sendPending.current = true;
    setSubmitting(true);
    onAction(action.send);
  }

  function chooseAttachment(source: 'photo' | 'file') {
    setAddVisible(false);
    if (attachments.length < CHAT_MAX_ATTACHMENTS) onAction(action.addAttachment, { source });
  }

  return (
    <View style={styles.screen}>
      <ScrollView
        ref={scroll}
        style={styles.transcript}
        contentContainerStyle={styles.transcriptContent}
        keyboardShouldPersistTaps="handled"
        onContentSizeChange={() => { if (items.length) scroll.current?.scrollToEnd({ animated: true }); }}
      >
        {items.map(item => <MessageBubble key={item.id} item={item} onAction={onAction} />)}
      </ScrollView>

      <View style={styles.composerOuter}>
        <View style={styles.composer}>
          <TextInput
            testID="neoChatComposer"
            accessibilityLabel="Message"
            value={localDraft}
            onChangeText={updateDraft}
            placeholder={voiceBusy ? voiceState.phase === 'thinking' ? 'Waiting for reply…' : 'Listening…' : 'Message'}
            placeholderTextColor="#8E8E93"
            multiline
            textAlignVertical="top"
            style={styles.input}
          />

          {(dictationState.error || voiceState.error) ? (
            <Text style={styles.error} accessibilityLiveRegion="polite">
              {dictationState.error || voiceState.error}
            </Text>
          ) : null}

          {attachments.length > 0 ? (
            <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={styles.attachments}>
              {attachments.map(attachment => (
                <View key={attachment.id} style={styles.attachment}>
                  <Text style={styles.attachmentIcon}>⌁</Text>
                  <Text numberOfLines={1} style={styles.attachmentName}>{attachment.name}</Text>
                  <Pressable
                    accessibilityRole="button"
                    accessibilityLabel={`Remove ${attachment.name}`}
                    testID={`neoChatRemoveAttachment-${attachment.id}`}
                    hitSlop={8}
                    onPress={() => onAction(action.removeAttachment, { id: attachment.id })}
                  ><Text style={styles.remove}>×</Text></Pressable>
                </View>
              ))}
            </ScrollView>
          ) : null}

          <View style={styles.actions}>
            <ActionButton
              testID="neoChatAdd"
              label={attachments.length >= CHAT_MAX_ATTACHMENTS ? 'Attachment limit reached' : 'Add photo or file'}
              symbol="＋"
              disabled={attachments.length >= CHAT_MAX_ATTACHMENTS}
              onPress={() => setAddVisible(true)}
            />
            <ActionButton testID="neoChatClearHistory" label="Clear chat history" symbol="▤" onPress={() => setClearVisible(true)} subdued />
            <View style={styles.spacer} />
            <ActionButton
              testID="neoChatVoiceConversation"
              label={voiceBusy ? 'Stop voice conversation' : 'Voice conversation'}
              value={voiceState.phase}
              symbol={voiceBusy ? '◉' : '◌'}
              color={voiceState.phase === 'listening' ? '#FF3B30' : voiceState.phase === 'thinking' || voiceState.phase === 'starting' ? '#FF9500' : voiceState.phase === 'speaking' ? '#007AFF' : undefined}
              onPress={() => onAction(action.toggleVoice)}
            />
            <ActionButton
              testID="neoChatMicrophone"
              label={dictationBusy ? 'Stop dictation' : 'Dictate'}
              value={dictationState.error || dictationState.phase}
              symbol={dictationBusy ? '■' : '🎙'}
              color={dictationState.phase === 'recording' ? '#FF3B30' : undefined}
              onPress={() => onAction(action.toggleDictation)}
            />
            <ActionButton
              testID="neoChatSend"
              label="Send"
              symbol="↑"
              onPress={send}
              disabled={!canSend}
              send
            />
          </View>
        </View>
      </View>

      <Modal transparent visible={clearVisible} animationType="fade" onRequestClose={() => setClearVisible(false)}>
        <View style={styles.scrim}>
          <View style={styles.dialog} accessibilityRole="alert">
            <Text style={styles.dialogTitle}>Clear chat messages on this phone?</Text>
            <Text style={styles.dialogBody}>This hides old messages in Neo Mobile. It does not delete Neo Master history or cancel queued messages.</Text>
            <View style={styles.dialogActions}>
              <Pressable accessibilityRole="button" accessibilityLabel="Cancel" style={styles.dialogButton} onPress={() => setClearVisible(false)}>
                <Text style={styles.dialogButtonText}>Cancel</Text>
              </Pressable>
              <Pressable
                testID="neoChatConfirmClear"
                accessibilityRole="button"
                accessibilityLabel="Clear displayed history"
                style={styles.dialogButton}
                onPress={() => { setClearVisible(false); onAction(action.clearHistory); }}
              ><Text style={[styles.dialogButtonText, styles.destructive]}>Clear displayed history</Text></Pressable>
            </View>
          </View>
        </View>
      </Modal>

      <Modal transparent visible={addVisible} animationType="fade" onRequestClose={() => setAddVisible(false)}>
        <View style={styles.scrim}>
          <View style={styles.dialog} accessibilityRole="menu">
            <Text style={styles.dialogTitle}>Add attachment</Text>
            <Pressable accessibilityRole="button" accessibilityLabel="Choose photo" style={styles.choice} onPress={() => chooseAttachment('photo')}>
              <Text style={styles.choiceText}>Photo library</Text>
            </Pressable>
            <Pressable accessibilityRole="button" accessibilityLabel="Choose file" style={styles.choice} onPress={() => chooseAttachment('file')}>
              <Text style={styles.choiceText}>Browse files</Text>
            </Pressable>
            <Pressable accessibilityRole="button" style={styles.dialogButton} onPress={() => setAddVisible(false)}>
              <Text style={styles.dialogButtonText}>Cancel</Text>
            </Pressable>
          </View>
        </View>
      </Modal>
    </View>
  );
}

function ActionButton({
  testID, label, value, symbol, onPress, disabled = false, subdued = false, send = false, color,
}: {
  testID: string;
  label: string;
  value?: string;
  symbol: string;
  onPress: () => void;
  disabled?: boolean;
  subdued?: boolean;
  send?: boolean;
  color?: string;
}) {
  return (
    <Pressable
      testID={testID}
      accessibilityRole="button"
      accessibilityLabel={label}
      accessibilityValue={value ? { text: value } : undefined}
      accessibilityState={{ disabled }}
      disabled={disabled}
      hitSlop={5}
      onPress={onPress}
      style={[styles.iconButton, disabled && styles.disabled, send && styles.sendButton]}
    >
      <Text style={[styles.icon, subdued && styles.subdued, send && styles.sendIcon, color ? { color } : null]}>{symbol}</Text>
    </Pressable>
  );
}

function MessageBubble({ item, onAction }: { item: ChatItem; onAction: ChatScreenProps['onAction'] }) {
  const owner = item.kind === 'owner';
  return (
    <View style={[styles.messageRow, owner ? styles.messageOwner : styles.messageOther]}>
      <View style={[styles.bubble, owner ? styles.ownerBubble : styles.otherBubble, item.status === 'pending' && styles.pending]} testID="neoChatMessage">
        <View style={styles.richContent}>
          {parseChatContent(displayMessageText(item)).map((part, index) => {
            if (part.kind === 'mermaid') {
              return (
                <Pressable
                  key={`mermaid-${index}`}
                  accessibilityRole="button"
                  accessibilityLabel="Preview Mermaid diagram"
                  testID="neoChatMermaid"
                  style={styles.previewCard}
                  onPress={() => onAction(action.previewMermaid, { source: part.source })}
                >
                  <Text style={styles.previewTitle}>▧  Mermaid diagram · Preview</Text>
                  <Text numberOfLines={3} style={styles.code}>{part.source}</Text>
                </Pressable>
              );
            }
            if (part.kind === 'markcut') {
              return (
                <Pressable
                  key={`markcut-${index}`}
                  accessibilityRole="button"
                  accessibilityLabel="Markcut video preview"
                  testID="neoChatMarkcutPreview"
                  style={styles.previewButton}
                  onPress={() => onAction(action.previewMarkcut, { hash: part.hash })}
                ><Text style={styles.previewLink}>▶  Markcut video preview</Text></Pressable>
              );
            }
            return <MarkdownText key={`markdown-${index}`} text={part.text} />;
          })}
        </View>
        {item.jobId ? (
          <Text testID="neoChatVerifiedJobReceipt" style={styles.receipt}>✓  Job #{item.jobId}</Text>
        ) : null}
        <Text style={styles.date}>{chatDateLabel(item.at)}</Text>
      </View>
    </View>
  );
}

function MarkdownText({ text }: { text: string }) {
  return (
    <Text selectable style={styles.messageText}>
      {text.split('\n').map((line, index) => {
        const heading = line.match(/^#{1,6}\s+(.*)$/);
        const list = line.match(/^\s*[-*+]\s+(.*)$/);
        const numbered = line.match(/^\s*\d+[.)]\s+(.*)$/);
        const value = heading?.[1] ?? list?.[1] ?? numbered?.[1] ?? line;
        const prefix = list ? '• ' : numbered ? `${line.match(/^\s*(\d+[.)])/)?.[1]} ` : '';
        return (
          <React.Fragment key={index}>
            {index > 0 ? '\n' : null}{prefix}
            {parseInlineMarkdown(value).map((token, tokenIndex) => (
              <Text
                key={`${index}-${tokenIndex}`}
                style={[
                  token.style === 'bold' || heading ? styles.bold : null,
                  token.style === 'italic' ? styles.italic : null,
                  token.style === 'strike' ? styles.strike : null,
                  token.style === 'code' ? styles.inlineCode : null,
                ]}
              >{token.text}</Text>
            ))}
          </React.Fragment>
        );
      })}
    </Text>
  );
}

const styles = StyleSheet.create({
  screen: { flex: 1, backgroundColor: '#FFFFFF' },
  transcript: { flex: 1 },
  transcriptContent: { paddingHorizontal: 16, paddingVertical: 14, gap: 12, flexGrow: 1 },
  messageRow: { width: '100%', flexDirection: 'row' },
  messageOwner: { justifyContent: 'flex-end', paddingLeft: 55 },
  messageOther: { justifyContent: 'flex-start', paddingRight: 55 },
  bubble: { maxWidth: '100%', borderRadius: 14, padding: 12, gap: 6, flexShrink: 1 },
  ownerBubble: { backgroundColor: '#0A84FF24' },
  otherBubble: { backgroundColor: '#F2F2F7' },
  pending: { opacity: 0.65 },
  richContent: { gap: 8 },
  messageText: { color: '#1C1C1E', fontSize: 16, lineHeight: 22 },
  bold: { fontWeight: '700' },
  italic: { fontStyle: 'italic' },
  strike: { textDecorationLine: 'line-through' },
  inlineCode: { fontFamily: 'Courier', backgroundColor: '#0000000D' },
  code: { color: '#3A3A3C', fontSize: 12, fontFamily: 'Courier', lineHeight: 17 },
  previewCard: { gap: 7, borderRadius: 10, padding: 10, backgroundColor: '#FFFFFF', borderWidth: StyleSheet.hairlineWidth, borderColor: '#D1D1D6' },
  previewTitle: { color: '#007AFF', fontSize: 14, fontWeight: '600' },
  previewButton: { paddingVertical: 4 },
  previewLink: { color: '#007AFF', fontSize: 15, fontWeight: '600' },
  receipt: { color: '#6D6D72', fontSize: 12, fontWeight: '500' },
  date: { color: '#8E8E93', fontSize: 11 },
  composerOuter: { paddingHorizontal: 10, paddingTop: 5, paddingBottom: 7 },
  composer: { paddingHorizontal: 13, paddingVertical: 10, borderRadius: 25, backgroundColor: '#F2F2F7', borderWidth: StyleSheet.hairlineWidth, borderColor: '#0000000C', gap: 7 },
  input: { minHeight: 24, maxHeight: 124, padding: 0, color: '#1C1C1E', fontSize: 16, lineHeight: 22 },
  error: { color: '#FF3B30', fontSize: 12 },
  attachments: { gap: 8, paddingVertical: 2 },
  attachment: { maxWidth: 190, flexDirection: 'row', alignItems: 'center', gap: 4, borderRadius: 18, paddingHorizontal: 9, paddingVertical: 6, backgroundColor: '#E5E5EA' },
  attachmentIcon: { color: '#3A3A3C' },
  attachmentName: { flexShrink: 1, color: '#3A3A3C', fontSize: 12 },
  remove: { color: '#636366', fontSize: 18, lineHeight: 19 },
  actions: { flexDirection: 'row', alignItems: 'center', gap: 8 },
  spacer: { flex: 1 },
  iconButton: { width: 30, height: 30, borderRadius: 15, alignItems: 'center', justifyContent: 'center' },
  disabled: { opacity: 0.35 },
  icon: { color: '#1C1C1E', fontSize: 19, lineHeight: 23, textAlign: 'center' },
  subdued: { color: '#8E8E93', fontSize: 16 },
  sendButton: { backgroundColor: '#1C1C1E' },
  sendIcon: { color: '#FFFFFF', fontSize: 17, fontWeight: '700', lineHeight: 21 },
  scrim: { flex: 1, backgroundColor: '#00000066', alignItems: 'center', justifyContent: 'center', padding: 24 },
  dialog: { width: '100%', maxWidth: 360, borderRadius: 16, backgroundColor: '#F7F7FA', padding: 18, gap: 12 },
  dialogTitle: { color: '#1C1C1E', fontSize: 17, fontWeight: '700' },
  dialogBody: { color: '#636366', fontSize: 14, lineHeight: 20 },
  dialogActions: { flexDirection: 'row', justifyContent: 'flex-end', gap: 10, marginTop: 6 },
  dialogButton: { alignSelf: 'flex-end', paddingVertical: 8, paddingHorizontal: 6 },
  dialogButtonText: { color: '#007AFF', fontSize: 15, fontWeight: '600' },
  destructive: { color: '#FF3B30' },
  choice: { paddingVertical: 11, borderTopWidth: StyleSheet.hairlineWidth, borderTopColor: '#D1D1D6' },
  choiceText: { color: '#007AFF', fontSize: 16 },
});
