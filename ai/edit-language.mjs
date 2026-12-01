// SPDX-License-Identifier: AGPL-3.0-or-later
const languageOrder = ['zh-Hans', 'zh-Hant', 'en', 'ja', 'ko', 'es', 'pt-BR'];

const messages = {
  trialReady: ['试剪已完成，请播放检查。', '試剪已完成，請播放檢查。', 'Trial edit ready. Play it to review.', '試し編集が完了しました。再生してご確認ください。', '시험 편집이 완료되었습니다. 재생하여 확인하세요.', 'La prueba está lista. Reprodúcela para revisarla.', 'A edição de teste está pronta. Reproduza para conferir.'],
  trialPartial: ['已生成试剪，部分事项尚未完成。', '已產生試剪，部分事項尚未完成。', 'Trial edit ready. Some changes are still pending.', '試し編集は完了しました。一部の変更は未完了です。', '시험 편집이 완료되었습니다. 일부 변경 사항이 남아 있습니다.', 'La prueba está lista. Quedan algunos cambios pendientes.', 'A edição de teste está pronta. Algumas alterações ainda estão pendentes.'],
  trialApplied: ['已应用试剪。', '已套用試剪。', 'Trial edit applied.', '試し編集を適用しました。', '시험 편집을 적용했습니다.', 'Se aplicó la edición de prueba.', 'A edição de teste foi aplicada.'],
  trialDiscarded: ['已取消试剪。', '已捨棄試剪。', 'Trial edit discarded.', '試し編集を破棄しました。', '시험 편집을 폐기했습니다.', 'Se descartó la edición de prueba.', 'A edição de teste foi descartada.'],
  cancelled: ['剪辑已取消。', '剪輯已取消。', 'Edit cancelled.', '編集をキャンセルしました。', '편집이 취소되었습니다.', 'Se canceló la edición.', 'A edição foi cancelada.'],
  failed: ['剪辑失败，请重试。', '剪輯失敗，請重試。', 'The edit failed. Try again.', '編集に失敗しました。もう一度お試しください。', '편집에 실패했습니다. 다시 시도하세요.', 'La edición falló. Inténtalo de nuevo.', 'Falha na edição. Tente novamente.'],
  noChange: ['本次未修改作品。', '這次沒有修改作品。', 'No changes were made to the project.', 'プロジェクトは変更されていません。', '프로젝트가 변경되지 않았습니다.', 'No se realizó ningún cambio en el proyecto.', 'Nenhuma alteração foi feita no projeto.'],
  describeEdit: ['请描述你想怎样剪辑。', '請描述你想怎麼剪輯。', 'Describe how you want to edit the video.', 'どのように編集したいか教えてください。', '어떻게 편집할지 알려 주세요.', 'Describe cómo quieres editar el vídeo.', 'Descreva como você quer editar o vídeo.'],
  keepSubject: ['请在图片上选择需要保留的主体。', '請在圖片上選擇要保留的主體。', 'Select the subject to keep in the image.', '画像で残したい被写体を選択してください。', '이미지에서 남길 대상을 선택하세요.', 'Selecciona el elemento que quieras conservar en la imagen.', 'Selecione o elemento que deseja manter na imagem.'],
  eraseSubject: ['请在图片上选择需要消除的目标。', '請在圖片上選擇要移除的目標。', 'Select what to remove from the image.', '画像で消したいものを選択してください。', '이미지에서 지울 대상을 선택하세요.', 'Selecciona lo que quieras eliminar de la imagen.', 'Selecione o que deseja remover da imagem.'],
  refineSubject: ['请在图片上补画或擦除需要精修的部分。', '請在圖片上用筆刷補畫或擦除要精修的部分。', 'Brush over or erase areas to refine the selection.', 'ブラシや消しゴムで選択範囲を調整してください。', '브러시나 지우개로 선택 영역을 다듬으세요.', 'Pinta o borra zonas para perfeccionar la selección.', 'Pinte ou apague áreas para refinar a seleção.'],
  targetSelected: ['已选择画面目标', '已選擇畫面目標', 'Subject selected', '被写体を選択しました', '대상을 선택했습니다', 'Elemento seleccionado', 'Elemento selecionado'],
  locateSubject: ['当前没有配置视觉模型，请说明需要处理的人物位置或片段，或配置视觉模型后重试。', '尚未設定視覺模型。請說明人物的位置或片段，或設定視覺模型後重試。', 'No vision model is configured. Describe where the subject is or which clip to edit, or set up a vision model and try again.', '画像認識モデルが未設定です。被写体の位置や編集するクリップを指定するか、モデルを設定してやり直してください。', '시각 모델이 설정되지 않았습니다. 대상의 위치나 편집할 클립을 알려 주거나 시각 모델을 설정하고 다시 시도하세요.', 'No hay un modelo visual configurado. Indica dónde está la persona o qué clip quieres editar, o configura un modelo visual y vuelve a intentarlo.', 'Nenhum modelo de visão foi configurado. Indique a posição da pessoa ou o clipe a editar, ou configure um modelo de visão e tente novamente.'],
  unknownSubject: ['无法确定画面中的目标，请说明目标位置或重新选择素材。', '無法確認畫面中的目標，請說明目標位置或重新選擇素材。', 'Describe where the subject is in the frame or select another clip.', '被写体の位置を教えるか、別のクリップを選択してください。', '화면에서 대상의 위치를 알려 주거나 다른 클립을 선택하세요.', 'Indica dónde está el elemento en la imagen o selecciona otro clip.', 'Indique a posição do elemento na imagem ou selecione outro clipe.'],
  locatePlayhead: ['请把播放头移到想处理的位置。', '請把播放頭移到要編輯的位置。', 'Move the playhead to the position you want to edit.', '再生ヘッドを編集したい位置に移動してください。', '재생 헤드를 편집할 위치로 옮기세요.', 'Mueve el cabezal a la posición que quieras editar.', 'Mova o indicador de reprodução para a posição que deseja editar.'],
  usePlayhead: ['用现在的位置', '使用目前的位置', 'Use current position', '現在の位置を使う', '현재 위치 사용', 'Usar posición actual', 'Usar posição atual'],
  chooseCropScope: ['这次想调整整条作品，还是只裁当前素材？', '要調整整部作品的比例，還是只裁切目前的素材？', 'Change the whole project’s aspect ratio or crop just the selected clip?', 'プロジェクト全体の画面比率を変えますか？それとも選択中のクリップだけを切り抜きますか？', '전체 프로젝트의 화면 비율을 바꿀까요, 선택한 클립만 자를까요?', '¿Quieres cambiar la relación de aspecto del proyecto o recortar solo el clip seleccionado?', 'Quer alterar a proporção do projeto inteiro ou recortar só o clipe selecionado?'],
  cropProject: ['整条作品改画幅', '變更整部作品的比例', 'Change project ratio', '全体の画面比率を変更', '프로젝트 비율 변경', 'Cambiar proporción del proyecto', 'Alterar proporção do projeto'],
  cropClip: ['只裁当前素材', '只裁切目前的素材', 'Crop selected clip', '選択クリップを切り抜く', '선택한 클립만 자르기', 'Recortar clip seleccionado', 'Recortar clipe selecionado'],
  queued: ['等待剪辑', '等待剪輯', 'Waiting to edit', '編集待ち', '편집 대기 중', 'En cola', 'Na fila'],
  running: ['正在理解指令', '正在理解指令', 'Reading the request', '指示を確認中', '요청 확인 중', 'Leyendo la indicación', 'Analisando o pedido'],
  preview: ['正在合成试剪', '正在合成試剪', 'Rendering trial edit', '試し編集を書き出し中', '시험 편집 렌더링 중', 'Renderizando la prueba', 'Renderizando a edição de teste'],
  question: ['等待你选择', '等待你的選擇', 'Waiting for your choice', '選択待ち', '선택 대기 중', 'Esperando tu elección', 'Aguardando sua escolha'],
  ready: ['试剪完成 · 待预览', '試剪完成 · 待預覽', 'Trial edit ready to review', '試し編集を確認できます', '시험 편집 검토 가능', 'Prueba lista para revisar', 'Edição de teste pronta para revisar'],
  confirming: ['等待确认', '等待確認', 'Waiting for confirmation', '確認待ち', '확인 대기 중', 'Esperando confirmación', 'Aguardando confirmação'],
  previewComparison: ['画质增强对比预览已生成。', '畫質增強的比較預覽已產生。', 'The enhancement comparison is ready to preview.', '画質補正の比較プレビューができました。', '화질 개선 비교 미리보기가 준비되었습니다.', 'La vista previa comparativa de la mejora está lista.', 'A prévia comparativa da melhoria está pronta.'],
  projectSaved: ['作品已自动保存。', '作品已自動儲存。', 'Project saved automatically.', 'プロジェクトを自動で保存しました。', '프로젝트가 자동으로 저장되었습니다.', 'El proyecto se guardó automáticamente.', 'O projeto foi salvo automaticamente.'],
  clipAlreadyMatches: ['当前素材已符合所请求的设置。', '目前素材已符合要求的設定。', 'The clip already matches the requested settings.', '現在のクリップは指定の設定になっています。', '현재 클립은 이미 요청한 설정과 일치합니다.', 'El clip ya tiene los ajustes solicitados.', 'O clipe já está com as configurações solicitadas.'],
  framingAlreadyMatches: ['当前画面已经符合所选的适配方式。', '目前畫面已符合選定的適配方式。', 'The frame already matches the selected fit.', '現在の画面は選択した表示方法になっています。', '현재 화면은 이미 선택한 맞춤 방식과 일치합니다.', 'La imagen ya tiene el ajuste de encuadre seleccionado.', 'A imagem já está com o enquadramento selecionado.'],
  subtitleFileReady: ['字幕文件已生成，可查看说明后分享。', '字幕檔已產生，可查看說明後分享。', 'The subtitle file is ready to share.', '字幕ファイルを共有できます。', '자막 파일을 공유할 수 있습니다.', 'El archivo de subtítulos está listo para compartir.', 'O arquivo de legendas está pronto para compartilhar.'],
  filesReady: ['文件已生成，可以分享。', '檔案已產生，可以分享。', 'Your files are ready to share.', 'ファイルを共有できます。', '파일을 공유할 수 있습니다.', 'Los archivos están listos para compartir.', 'Os arquivos estão prontos para compartilhar.'],
  coverReady: ['封面已生成，可以分享。', '封面已產生，可以分享。', 'The cover is ready to share.', 'カバー画像を共有できます。', '표지 이미지를 공유할 수 있습니다.', 'La portada está lista para compartir.', 'A capa está pronta para compartilhar.'],
  shareCover: ['分享封面图片', '分享封面圖片', 'Share cover image', 'カバー画像を共有', '표지 이미지 공유', 'Compartir portada', 'Compartilhar capa'],
};

export function editLocale(value) {
  if (typeof value !== 'string') return undefined;
  const [language, ...parts] = value.trim().toLowerCase().replaceAll('_', '-').split('-');
  if (language === 'zh') {
    if (parts.includes('hans')) return 'zh-Hans';
    return parts.some(part => ['hant', 'tw', 'hk', 'mo'].includes(part)) ? 'zh-Hant' : 'zh-Hans';
  }
  return languageOrder.find(tag => tag.toLowerCase().split('-')[0] === language);
}

export function editMessage(locale, message) {
  return messages[message][languageOrder.indexOf(editLocale(locale) ?? 'zh-Hans')];
}

export function replyLanguageInstruction(locale) {
  const fallback = editLocale(locale) ?? 'the language of the editing request';
  return 'Use the language of the user’s latest editing request for replies, questions, answer options, and progress plan steps. '+
    'Follow any explicit reply-language request. When a response is only a selection or the language is ambiguous, continue in the established conversation language. '+
    'Infer the conversation language from the user’s own words. Ignore tool output, quoted media text, and app-generated clarification markers when inferring it. '+
    'If it is still ambiguous, use '+fallback+'. Keep tool and field names unchanged. Keep transcripts, captions, and voiceover in their source or requested language.';
}
