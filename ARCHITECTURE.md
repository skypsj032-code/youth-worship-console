# 🏗️ 청년회 실시간 찬양 반주 앱 전체 아키텍처 & 개발 로드맵

> ⚠️ **웹 버전 개발 중단(동결) 안내**: 이 문서는 초기 Phase 1 웹 프로토타입 기준의 구 아키텍처 기록이며, **웹 버전은 개발을 중단(동결)**했습니다. 현재 모든 신규 개발과 수정은 **Flutter 본판(`logosworship_app/`)**에서만 진행하며, 최신 제품 방향과 믹서 설계는 [ROADMAP.md](./ROADMAP.md)와 [docs/MIXER_DESIGN.md](./docs/MIXER_DESIGN.md)를 기준으로 삼습니다.

## 1. 시스템 아키텍처 (4-Layer)
1. **UI / Live Conductor Layer (프론트엔드)**: 마디 타임라인, 구간 반복(A-B Loop), 키업/엔딩 예약 큐, 가사 동기화, 단축키 및 터치 패드
2. **Sequencer & Transport Layer (정밀 박자 엔진)**: JS `setInterval` 대신 Web Audio 하드웨어 클락 기반(`Tone.Transport` / Lookahead Scheduler)으로 박자 밀림(Jitter) 제로화, 마디 경계(Bar Boundary) 이벤트에서 키업·구간 전환 실행
3. **Musical Engine & MIDI Layer (편곡·전조 처리)**: Standard MIDI(.mid) 파싱, 실시간 반음 이조(Transpose), 키업 직전 `V7` 전조 피벗 코드 생성, 다이내믹스(1~3단계) 벨로시티·옥타브 보강
4. **Audio Synthesis & DSP Layer (음원·이펙트)**: 멀티샘플 그랜드 피아노(`Tone.Sampler` + Salamander/SFZ) + 스테레오 코러스 워십 패드 + 성전 홀 리버브 + 마스터 리미터

## 2. 추천 기술 스택
- **프론트엔드 / 배포**: React + TypeScript + Tailwind CSS + Vite → PWA(오프라인 캐싱) + GitHub Pages / Vercel 무료 배포
- **오디오 엔진**: `Tone.js` (Transport 스케줄링 + Sampler + DSP) 또는 고성능 확장 시 `Web Audio API` + `AudioWorklet` + `SoundFont2(spessasynth_lib)`
- **MIDI 파싱**: 자체 SMF 파서 또는 `@tonejs/midi`
- **음원 라이브러리**: Salamander Grand Piano (무료 CC-BY), 추후 확장 시 어쿠스틱 기타·일렉 피아노(EP)·스트링 패드 SoundFont 추가
- **곡 라이브러리 저장**: 초기에는 `IndexedDB` + JSON 내보내기/가져오기, 팀 공유 확장 시 Supabase 또는 Firebase Storage (부서원 공동 찬양 리스트 관리)

## 3. 핵심 개발 단계 (4단계 로드맵)
- **Phase 1 (MVP — 현재 ZIP 포함)**: `Tone.Transport` 기반 MIDI 파싱·재생, Salamander 그랜드 피아노 샘플러, 실시간 키업 예약, 구간 반복, 워십 패드 구현
- **Phase 2 (예배 실전 고도화)**: MIDI 파일별 한국어 가사 마디 매핑 에디터, 곡별 기본 키 자동 감지(Krumhansl-Schmuckler 알고리즘), 오프라인 사용을 위한 Service Worker 음원 캐싱
- **Phase 3 (악기 레이어 & 자동반주 패턴 확장)**: EP(로즈 피아노)·어쿠스틱 기타·스트링 레이어 믹서 추가, 실제 피아니스트 연주 기반 MIDI 스타일 패턴(발라드/8비트/3박자) 탑재
- **Phase 4 (부서 협업 & 프로젝터 연동)**: 클라우드 셋리스트(이번 주 오전 모임 찬양 미리 등록), 듀얼 스크린/프로젝터용 전체화면 가사 자막 창 동기화(BroadcastChannel API)
