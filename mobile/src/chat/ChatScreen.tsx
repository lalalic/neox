import {SymbolView, type SymbolViewProps} from 'expo-symbols';
import {MermaidView} from '../mermaid/MermaidView';
import React, { useEffect, useMemo, useRef, useState } from 'react';
import {
  Modal,
  PlatformColor,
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
  parseMarkdownBlocks,
} from './model';
import type { ChatAttachment, ChatDictationState, ChatItem, ChatVoiceState } from './model';

export type ChatScreenProps = {
  items: readonly ChatItem[];
  attachments: readonly ChatAttachment[];
  draft: string;
  voiceState: ChatVoiceState;
  dictationState: ChatDictationState;
  onAction: (action: string, payload?: Record<string, unknown>) => void;
  destination?: {label:string;choose:()=>void};
  textOnly?: boolean;
  compactAgent?: boolean;
  attachmentLimit?: number;
  blocked?: boolean;
  composerError?: string;
  placeholder?: string;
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
  onAction, destination, textOnly=false, compactAgent=false, attachmentLimit=CHAT_MAX_ATTACHMENTS, blocked=false, composerError, placeholder,
}: ChatScreenProps) {
  const [localDraft, setLocalDraft] = useState(draft);
  const [addVisible, setAddVisible] = useState(false);
  const nextPicker=useRef<'photo'|'file'|null>(null);
  const [submitting, setSubmitting] = useState(false);
  const draftRef = useRef(draft);
  const sendPending = useRef(false);
  const sendUnlockTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const scroll = useRef<React.ElementRef<typeof ScrollView>>(null);
  const nearBottom = useRef(true);
  const attachmentKey = useMemo(() => attachments.map(({ id }) => id).join('\u0000'), [attachments]);

  useEffect(() => {
    draftRef.current = draft;
    setLocalDraft(draft);
    sendPending.current = false;
    setSubmitting(false);
    if (sendUnlockTimer.current) clearTimeout(sendUnlockTimer.current);
  }, [draft]);
  useEffect(() => {
    sendPending.current = false;
    setSubmitting(false);
    if (sendUnlockTimer.current) clearTimeout(sendUnlockTimer.current);
  }, [attachmentKey]);
  useEffect(() => () => {
    if (sendUnlockTimer.current) clearTimeout(sendUnlockTimer.current);
  }, []);
  useEffect(() => {
    if (items.length && nearBottom.current) scroll.current?.scrollToEnd({ animated: true });
  }, [items.length]);

  const voiceBusy = voiceState.phase === 'starting' || voiceState.phase === 'listening' ||
    voiceState.phase === 'thinking' || voiceState.phase === 'speaking';
  const dictationBusy = dictationState.phase === 'starting' || dictationState.phase === 'recording';
  const canSend = composerCanSend(localDraft, attachments.length) &&
    Array.from(localDraft).length <= CHAT_MAX_LENGTH && !submitting && !blocked;

  function updateDraft(value: string) {
    const next = clampDraft(value);
    draftRef.current = next;
    setLocalDraft(next);
    onAction(action.changeDraft, { draft: next });
  }

  function send() {
    const currentDraft = draftRef.current;
    if (!composerCanSend(currentDraft, attachments.length) ||
        Array.from(currentDraft).length > CHAT_MAX_LENGTH || sendPending.current || blocked) return;
    sendPending.current = true;
    setSubmitting(true);
    onAction(action.send);
    // Native validation/persistence can reject without changing the draft prop.
    // Release the duplicate-tap guard so the owner can correct or retry.
    sendUnlockTimer.current = setTimeout(() => {
      sendPending.current = false;
      setSubmitting(false);
    }, 2500);
  }

  function chooseAttachment(source: 'photo' | 'file') {
    // Swift must not present the file/photo picker over a dismissing RN modal.
    nextPicker.current=source;
    setAddVisible(false);
  }

  return (
    <View style={styles.screen}>
      <ScrollView
        ref={scroll}
        style={styles.transcript}
        contentContainerStyle={styles.transcriptContent}
        keyboardShouldPersistTaps="handled"
        onScroll={event => {
          const { contentOffset, contentSize, layoutMeasurement } = event.nativeEvent;
          nearBottom.current = contentSize.height - layoutMeasurement.height - contentOffset.y < 72;
        }}
        scrollEventThrottle={100}
        onContentSizeChange={() => { if (items.length && nearBottom.current) scroll.current?.scrollToEnd({ animated: true }); }}
      >
        {items.map(item => <MessageBubble key={item.id} item={item} onAction={onAction} />)}
      </ScrollView>

      <View style={styles.composerOuter}>
        <View style={styles.composer}>
          <TextInput
            testID="neoChatComposer"
            accessibilityLabel="Message"
            accessibilityHint={compactAgent ? placeholder : undefined}
            value={localDraft}
            onChangeText={updateDraft}
            placeholder={placeholder??(voiceBusy ? voiceState.phase === 'thinking' ? 'Waiting for reply…' : 'Listening…' : 'Message')}
            placeholderTextColor={PlatformColor('placeholderText')}
            multiline
            textAlignVertical="top"
            style={[styles.input,compactAgent&&styles.dotInput]}
          />

          {composerError && localDraft.trim() ?
            <Text style={styles.error} accessibilityLiveRegion="polite">{composerError}</Text> : null}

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
            {!textOnly ? <>
              <ActionButton
                testID="neoChatAdd"
                label={attachments.length >= attachmentLimit ? 'Attachment limit reached' : 'Add photo or file'}
                symbol="plus"
                disabled={attachments.length >= attachmentLimit}
                onPress={() => setAddVisible(true)}
              />
              <ActionButton testID="neoChatClearHistory" label="Clear chat history" symbol="trash"
                onPress={() => onAction(action.clearHistory)} subdued />
            </> : null}
            <View style={styles.spacer}/>
            {!textOnly ? <>
              <ActionButton
                testID="neoChatVoiceConversation"
                label={voiceBusy ? 'Stop voice conversation' : 'Voice conversation'}
                value={voiceState.phase}
                symbol={voiceState.phase === 'listening' ? 'waveform.circle.fill' : voiceState.phase === 'thinking' ? 'ellipsis.circle.fill' : voiceState.phase === 'speaking' ? 'speaker.wave.2.fill' : 'waveform.circle'}
                color={voiceState.phase === 'listening' ? '#FF3B30' : voiceState.phase === 'thinking' || voiceState.phase === 'starting' ? '#FF9500' : voiceState.phase === 'speaking' ? '#007AFF' : undefined}
                onPress={() => onAction(action.toggleVoice)}
              />
              <ActionButton
                testID="neoChatMicrophone"
                label={dictationBusy ? 'Stop dictation' : 'Dictate'}
                value={dictationState.error || dictationState.phase}
                symbol={dictationState.phase === 'recording' ? 'stop.fill' : 'mic'}
                color={dictationState.phase === 'recording' ? '#FF3B30' : undefined}
                onPress={() => onAction(action.toggleDictation)}
              />
            </> : null}
            <ActionButton
              testID="neoChatSend"
              label="Send"
              symbol="arrow.up"
              onPress={send}
              disabled={!canSend}
              send
            />
            {destination ? <View pointerEvents="box-none" style={[styles.destinationOverlay, compactAgent && styles.agentDestinationOverlay]}>
              <Pressable accessibilityRole="button" accessibilityLabel={`Chat destination, ${destination.label}`}
                testID="neoChatDestination" onPress={destination.choose} style={[styles.destination, !compactAgent && styles.mainDestination]}>
                <Text numberOfLines={1} style={styles.destinationText}>{destination.label} ▾</Text>
              </Pressable>
            </View> : null}
          </View>
        </View>
      </View>

      <Modal transparent visible={addVisible} animationType="fade" onRequestClose={() => setAddVisible(false)}
        onDismiss={()=>{
          const source=nextPicker.current;
          nextPicker.current=null;
          if (source && attachments.length<attachmentLimit) onAction(action.addAttachment,{source});
        }}>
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
      <SymbolView name={symbol as SymbolViewProps['name']} size={send?15:17}
        tintColor={send?PlatformColor('systemBackground'):color ?? (subdued?PlatformColor('secondaryLabel'):PlatformColor('label'))} accessible={false}/>
    </Pressable>
  );
}

function MessageBubble({ item, onAction }: { item: ChatItem; onAction: ChatScreenProps['onAction'] }) {
  const owner = item.kind === 'owner';
  return (
    <View style={[styles.messageRow, owner ? styles.messageOwner : styles.messageOther]}>
      <View style={[styles.bubble, !owner && styles.otherBubble, item.status === 'pending' && styles.pending]} testID="neoChatMessage">
        {owner?<View pointerEvents="none" style={styles.ownerBubble}/>:null}
        <View style={styles.richContent}>
          {parseChatContent(displayMessageText(item)).map((part, index) => {
            if (part.kind === 'mermaid') {
              return <MermaidView key={`mermaid-${index}`} source={part.source}/>;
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
        <Text style={styles.date}>{item.dateLabel || chatDateLabel(item.at)}</Text>
      </View>
    </View>
  );
}

function MarkdownText({ text }: { text: string }) {
  return (
    <View style={styles.markdown}>
      {parseMarkdownBlocks(text).map((block, blockIndex) => {
        if (block.kind === 'space') return <View key={`space-${blockIndex}`} style={styles.blankLine} />;
        if (block.kind === 'code') return (
          <View key={`code-${blockIndex}`} style={styles.codeBlock}>
            {block.language ? <Text style={styles.codeLanguage}>{block.language}</Text> : null}
            <ScrollView horizontal nestedScrollEnabled showsHorizontalScrollIndicator style={styles.codeScroll}>
              <Text selectable style={styles.code}>{block.text || ' '}</Text>
            </ScrollView>
          </View>
        );
        if (block.kind === 'list') return (
          <View key={`list-${blockIndex}`} style={styles.list}>
            {block.items.map((item, itemIndex) => (
              <View key={`item-${itemIndex}`} style={[styles.listItem, { paddingLeft: Math.min(item.depth, 8) * 16 }]}>
                <Text style={styles.listMarker}>{item.checked !== undefined ? item.checked ? '☑' : '☐' : item.ordered ? item.marker : '•'}</Text>
                <Text selectable style={styles.messageText}>{renderInline(item.text)}</Text>
              </View>
            ))}
          </View>
        );
        if (block.kind === 'quote') return (
          <View key={`quote-${blockIndex}`} style={styles.quote}>
            <Text selectable style={styles.quoteText}>{renderInline(block.text)}</Text>
          </View>
        );
        const headingStyle = block.kind === 'heading' ? styles[`heading${block.level}` as keyof typeof styles] : null;
        return <Text key={`text-${blockIndex}`} selectable style={[styles.messageText, headingStyle]}>{renderInline(block.text)}</Text>;
      })}
    </View>
  );
}

function renderInline(text: string) {
  return parseInlineMarkdown(text).map((token, tokenIndex) => (
    <Text key={tokenIndex} style={[
      token.style === 'bold' ? styles.bold : null,
      token.style === 'italic' ? styles.italic : null,
      token.style === 'strike' ? styles.strike : null,
      token.style === 'code' ? styles.inlineCode : null,
      token.style === 'link' ? styles.link : null,
    ]}>{token.text}</Text>
  ));
}

const styles = StyleSheet.create({
  destinationOverlay: {position:'absolute',left:0,right:0,top:0,bottom:0,alignItems:'center',justifyContent:'center'},
  agentDestinationOverlay: {left:76,right:114},
  mainDestination: {maxWidth:'42%'},
  destination: {maxWidth:'100%',minHeight:30,paddingHorizontal:10,justifyContent:'center'},
  destinationText: {color:PlatformColor('systemBlue'),fontSize:14,fontWeight:'500',textAlign:'center'},
  screen: { flex: 1, backgroundColor: PlatformColor('systemBackground') },
  transcript: { flex: 1 },
  transcriptContent: { paddingHorizontal: 16, paddingVertical: 14, gap: 12, flexGrow: 1 },
  messageRow: { width: '100%', flexDirection: 'row' },
  messageOwner: { justifyContent: 'flex-end', paddingLeft: 55 },
  messageOther: { justifyContent: 'flex-start', paddingRight: 55 },
  bubble: { maxWidth: '100%', borderRadius: 14, padding: 12, gap: 6, flexShrink: 1 },
  ownerBubble: { ...StyleSheet.absoluteFill, backgroundColor: PlatformColor('systemBlue'), opacity: 0.14, borderRadius: 14 },
  otherBubble: { backgroundColor: PlatformColor('secondarySystemBackground') },
  pending: { opacity: 0.65 },
  richContent: { gap: 0, flexShrink: 1 },
  markdown: { gap: 0, flexShrink: 1 },
  blankLine: { height: 10 },
  heading1: { fontSize: 26, lineHeight: 32, fontWeight: '700', marginVertical: 5 },
  heading2: { fontSize: 23, lineHeight: 29, fontWeight: '700', marginVertical: 4 },
  heading3: { fontSize: 20, lineHeight: 26, fontWeight: '700', marginVertical: 3 },
  heading4: { fontSize: 18, lineHeight: 24, fontWeight: '700' },
  heading5: { fontSize: 17, lineHeight: 23, fontWeight: '700' },
  heading6: { fontSize: 16, lineHeight: 22, fontWeight: '700' },
  list: { gap: 3, paddingVertical: 2 },
  listItem: { flexDirection: 'row', alignItems: 'flex-start', gap: 7, maxWidth: '100%' },
  listMarker: { minWidth: 18, color: PlatformColor('secondaryLabel'), fontSize: 15, lineHeight: 22 },
  quote: { borderLeftWidth: 3, borderLeftColor: PlatformColor('systemGray3'), paddingLeft: 10, marginVertical: 3 },
  quoteText: { color: PlatformColor('secondaryLabel'), fontSize: 15, lineHeight: 22, flexShrink: 1 },
  messageText: { color: PlatformColor('label'), fontSize: 16, lineHeight: 22, flexShrink: 1 },
  bold: { fontWeight: '700' },
  italic: { fontStyle: 'italic' },
  strike: { textDecorationLine: 'line-through' },
  inlineCode: { fontFamily: 'Courier', backgroundColor: PlatformColor('tertiarySystemFill') },
  link: { color: PlatformColor('systemBlue'), textDecorationLine: 'underline' },
  codeBlock: { borderRadius: 8, backgroundColor: PlatformColor('secondarySystemBackground'), overflow: 'hidden', marginVertical: 3 },
  codeLanguage: { color: PlatformColor('secondaryLabel'), fontSize: 11, paddingHorizontal: 10, paddingTop: 8, textTransform: 'uppercase' },
  codeScroll: { maxWidth: '100%', padding: 10 },
  code: { color: PlatformColor('label'), fontSize: 12, fontFamily: 'Courier', lineHeight: 17 },
  previewCard: { gap: 7, borderRadius: 10, padding: 10, backgroundColor: PlatformColor('systemBackground'), borderWidth: StyleSheet.hairlineWidth, borderColor: '#D1D1D6' },
  previewTitle: { color: '#007AFF', fontSize: 14, fontWeight: '600' },
  previewButton: { paddingVertical: 4 },
  previewLink: { color: PlatformColor('systemBlue'), fontSize: 15, fontWeight: '600' },
  receipt: { color: PlatformColor('secondaryLabel'), fontSize: 12, fontWeight: '500' },
  date: { color: PlatformColor('secondaryLabel'), fontSize: 11 },
  composerOuter: { paddingHorizontal: 10, paddingTop: 5, paddingBottom: 7 },
  composer: { paddingHorizontal: 13, paddingVertical: 10, borderRadius: 25, backgroundColor: PlatformColor('secondarySystemBackground'), borderWidth: StyleSheet.hairlineWidth, borderColor: '#0000000C', gap: 7 },
  dotInput: {minHeight:38,paddingVertical:5},
  input: { minHeight: 24, maxHeight: 124, padding: 0, color: PlatformColor('label'), fontSize: 16, lineHeight: 22 },
  error: { color: PlatformColor('systemRed'), fontSize: 12 },
  attachments: { gap: 8, paddingVertical: 2 },
  attachment: { maxWidth: 190, flexDirection: 'row', alignItems: 'center', gap: 4, borderRadius: 18, paddingHorizontal: 9, paddingVertical: 6, backgroundColor: PlatformColor('tertiarySystemFill') },
  attachmentIcon: { color: PlatformColor('label') },
  attachmentName: { flexShrink: 1, color: PlatformColor('label'), fontSize: 12 },
  remove: { color: PlatformColor('secondaryLabel'), fontSize: 18, lineHeight: 19 },
  actions: { flexDirection: 'row', alignItems: 'center', minHeight: 32, gap: 8 },
  spacer: { flex: 1 },
  iconButton: { width: 30, height: 30, borderRadius: 15, alignItems: 'center', justifyContent: 'center' },
  disabled: { opacity: 0.35 },
  icon: { color: '#1C1C1E', fontSize: 19, lineHeight: 23, textAlign: 'center' },
  subdued: { color: '#8E8E93', fontSize: 16 },
  sendButton: { backgroundColor: PlatformColor('label') },
  sendIcon: { color: '#FFFFFF', fontSize: 17, fontWeight: '700', lineHeight: 21 },
  scrim: { flex: 1, backgroundColor: '#00000066', alignItems: 'center', justifyContent: 'center', padding: 24 },
  dialog: { width: '100%', maxWidth: 360, borderRadius: 16, backgroundColor: PlatformColor('secondarySystemGroupedBackground'), padding: 18, gap: 12 },
  dialogTitle: { color: PlatformColor('label'), fontSize: 17, fontWeight: '700' },
  dialogBody: { color: PlatformColor('secondaryLabel'), fontSize: 14, lineHeight: 20 },
  dialogActions: { flexDirection: 'row', justifyContent: 'flex-end', gap: 10, marginTop: 6 },
  dialogButton: { alignSelf: 'flex-end', paddingVertical: 8, paddingHorizontal: 6 },
  dialogButtonText: { color: '#007AFF', fontSize: 15, fontWeight: '600' },
  destructive: { color: '#FF3B30' },
  choice: { paddingVertical: 11, borderTopWidth: StyleSheet.hairlineWidth, borderTopColor: '#D1D1D6' },
  choiceText: { color: '#007AFF', fontSize: 16 },
});
