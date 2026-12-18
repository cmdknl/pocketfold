//! In-memory [`PocketService`] with canned data, for exercising the server by hand
//! (`pocketfold run --demo`) until the real registry exists.

use std::sync::Mutex;
use std::time::Duration;

use async_trait::async_trait;
use pocket_api::{
    Agent, AgentList, AgentQuest, AgentRole, AgentStatus, FullToolOutput, Message, MessageBody,
    MessagePage, Pending, PendingKind, PendingOption, PermissionMode, PhoneStats, Project,
    ProjectAllTime, ProjectDay, ProjectList, ProjectStats, Quest, QuestList, QuestRole, QuestStage,
    QuestStats, RespondRequest, RoleState, StartQuestRequest, StartedAgent, StartedQuest,
    StatRecords, Stats, StreamEvent, UploadedImage, WeekStats,
};
use pocket_core::{PocketService, QuestTool, Result, ServiceError};
use tokio::sync::broadcast;

const WORKER: &str = "demo-worker";
const ASKER: &str = "demo-asker";
const DEMO_PROJECT: &str = "garden-notes";
/// The worker leads this quest and the asker is its builder.
const DEMO_QUEST: &str = "q1";

pub struct DemoService {
    events: broadcast::Sender<StreamEvent>,
    asker_status: Mutex<AgentStatus>,
    worker_messages: Mutex<Vec<Message>>,
    quest_stage: Mutex<QuestStage>,
}

impl DemoService {
    /// Must be called inside a Tokio runtime: spawns a task that toggles the worker's status.
    pub fn new() -> std::sync::Arc<Self> {
        let (events, _) = broadcast::channel(64);
        let svc = std::sync::Arc::new(Self {
            events,
            asker_status: Mutex::new(AgentStatus::Blocked),
            quest_stage: Mutex::new(QuestStage::Brief),
            worker_messages: Mutex::new(vec![
                msg(
                    "m1",
                    MessageBody::UserText {
                        text: "Run the tests".into(),
                    },
                ),
                msg(
                    "m2",
                    MessageBody::ToolCall {
                        tool: "Bash".into(),
                        summary: "cargo test".into(),
                        call_id: Some("demo-call-1".into()),
                    },
                ),
                msg(
                    "m3",
                    MessageBody::ToolResult {
                        tool: "Bash".into(),
                        call_id: Some("demo-call-1".into()),
                        preview: "test result: ok. 12 passed".into(),
                        truncated: true,
                        is_error: false,
                    },
                ),
                msg(
                    "m4",
                    MessageBody::AssistantText {
                        text: "All tests pass.".into(),
                    },
                ),
            ]),
        });
        let weak = std::sync::Arc::downgrade(&svc);
        tokio::spawn(async move {
            let mut working = false;
            loop {
                tokio::time::sleep(Duration::from_secs(10)).await;
                let Some(svc) = weak.upgrade() else { break };
                working = !working;
                let status = if working {
                    AgentStatus::Working
                } else {
                    AgentStatus::Idle
                };
                let _ = svc.events.send(StreamEvent::StatusChanged {
                    id: WORKER.into(),
                    status,
                });
            }
        });
        svc
    }
}

fn msg(id: &str, body: MessageBody) -> Message {
    Message {
        id: id.into(),
        timestamp: None,
        body,
    }
}

fn check(agent: &str) -> Result<()> {
    match agent {
        WORKER | ASKER => Ok(()),
        _ => Err(ServiceError::AgentNotFound),
    }
}

#[async_trait]
impl PocketService for DemoService {
    async fn list_agents(&self) -> Result<AgentList> {
        let asker = *self.asker_status.lock().map_err(|_| poisoned())?;
        let stage = *self.quest_stage.lock().map_err(|_| poisoned())?;
        let agent = |id: &str, title: &str, status| Agent {
            id: id.into(),
            title: title.into(),
            project: "garden-notes".into(),
            worktree: None,
            status,
            permission_mode: PermissionMode::Manual,
            last_activity: None,
            has_transcript: id == WORKER,
            quest: Some(AgentQuest {
                id: DEMO_QUEST.into(),
                goal: "Demo quest".into(),
                stage,
            }),
            role: Some(AgentRole {
                name: if id == WORKER {
                    "STRATEGIST"
                } else {
                    "BUILDER"
                }
                .into(),
                leads: id == WORKER,
            }),
        };
        Ok(AgentList {
            agents: vec![
                agent(WORKER, "Demo worker", AgentStatus::Idle),
                agent(ASKER, "Demo asker", asker),
            ],
        })
    }

    async fn messages(
        &self,
        agent: &str,
        before: Option<&str>,
        limit: usize,
    ) -> Result<MessagePage> {
        check(agent)?;
        if agent != WORKER {
            return Err(ServiceError::NoTranscript);
        }
        let all = self.worker_messages.lock().map_err(|_| poisoned())?;
        let end = match before {
            None => all.len(),
            Some(b) => all
                .iter()
                .position(|m| m.id == b)
                .ok_or(ServiceError::MessageNotFound)?,
        };
        let start = end.saturating_sub(limit);
        Ok(MessagePage {
            messages: all[start..end].to_vec(),
            next_before: (start > 0).then(|| all[start].id.clone()),
        })
    }

    async fn full_tool_output(&self, agent: &str, message: &str) -> Result<FullToolOutput> {
        check(agent)?;
        match (agent, message) {
            (WORKER, "m3") => Ok(FullToolOutput {
                id: message.into(),
                text: "running 12 tests\n............\ntest result: ok. 12 passed".into(),
            }),
            _ => Err(ServiceError::MessageNotFound),
        }
    }

    async fn prompt(&self, agent: &str, text: &str, images: &[String], direct: bool) -> Result<()> {
        check(agent)?;
        if agent == ASKER && !direct {
            return Err(ServiceError::MemberNeedsDirect);
        }
        if agent == ASKER
            && *self.asker_status.lock().map_err(|_| poisoned())? == AgentStatus::Blocked
        {
            return Err(ServiceError::AgentBlocked);
        }
        if agent == WORKER {
            let mut all = self.worker_messages.lock().map_err(|_| poisoned())?;
            let after = all.last().map(|m| m.id.clone());
            let id = format!("m{}", all.len() + 1);
            let text = match images.len() {
                0 => text.to_owned(),
                n => format!("{text} ({n} image(s): not stored in the demo)"),
            };
            all.push(msg(&id, MessageBody::UserText { text }));
            let _ = self.events.send(StreamEvent::MessagesAppended {
                id: WORKER.into(),
                after,
            });
        }
        Ok(())
    }

    async fn pending(&self, agent: &str) -> Result<Pending> {
        check(agent)?;
        if agent != ASKER
            || *self.asker_status.lock().map_err(|_| poisoned())? != AgentStatus::Blocked
        {
            return Err(ServiceError::NotPending);
        }
        Ok(Pending {
            fingerprint: "demo-prompt".into(),
            screen: "Bash command\n│ cargo build\nDo you want to proceed?".into(),
            options: vec![
                PendingOption {
                    number: 1,
                    label: "Yes".into(),
                },
                PendingOption {
                    number: 2,
                    label: "Yes, and don't ask again".into(),
                },
                PendingOption {
                    number: 3,
                    label: "No".into(),
                },
            ],
            kind: Some(PendingKind::Permission),
            tool: Some("Bash".into()),
            subject: Some("cargo build".into()),
        })
    }

    async fn respond(&self, agent: &str, response: RespondRequest) -> Result<()> {
        if self.pending(agent).await?.fingerprint != response.fingerprint {
            return Err(ServiceError::PromptChanged);
        }
        *self.asker_status.lock().map_err(|_| poisoned())? = AgentStatus::Working;
        let _ = self.events.send(StreamEvent::StatusChanged {
            id: ASKER.into(),
            status: AgentStatus::Working,
        });
        Ok(())
    }

    fn list_projects(&self) -> ProjectList {
        ProjectList {
            projects: vec![Project {
                key: DEMO_PROJECT.into(),
            }],
        }
    }

    /// Nothing starts in the demo: answers with the existing worker.
    async fn start_agent(
        &self,
        project: &str,
        prompt: Option<&str>,
        images: &[String],
    ) -> Result<StartedAgent> {
        if project != DEMO_PROJECT {
            return Err(ServiceError::ProjectNotFound);
        }
        let agents = self.list_agents().await?.agents;
        let agent = agents
            .into_iter()
            .find(|a| a.id == WORKER)
            .ok_or(ServiceError::AgentNotFound)?;
        if let Some(text) = prompt {
            self.prompt(WORKER, text, images, false).await?;
        }
        Ok(StartedAgent {
            agent,
            prompt_sent: prompt.is_some(),
        })
    }

    /// The demo keeps no images: it hands out an id and forgets the bytes.
    fn upload_image(&self, content_type: &str, bytes: &[u8]) -> Result<UploadedImage> {
        if !content_type.starts_with("image/") || bytes.is_empty() {
            return Err(ServiceError::BadRequest("not an image".into()));
        }
        Ok(UploadedImage {
            id: "demo-image".into(),
        })
    }

    /// Nothing closes in the demo.
    async fn close_agent(&self, agent: &str) -> Result<()> {
        check(agent)
    }

    async fn stats(&self) -> Result<Stats> {
        let mut hourly = vec![0; 24];
        hourly[9] = 14;
        hourly[10] = 23;
        Ok(Stats {
            generated_at: "2026-11-15T10:30:00Z".into(),
            time_zone: "Europe/Amsterdam".into(),
            today: "2026-11-15".into(),
            data_since: Some("2026-10-25T12:39:03Z".into()),
            observed_since: "2026-11-15T08:00:00Z".into(),
            projects: vec![ProjectStats {
                project: DEMO_PROJECT.into(),
                today: ProjectDay {
                    tool_calls: [
                        ("Bash".to_owned(), 21),
                        ("Edit".to_owned(), 9),
                        ("Read".to_owned(), 7),
                    ]
                    .into(),
                    hourly: hourly.clone(),
                    worked_minutes: 52,
                    waited_minutes: 4,
                    prompts: 6,
                },
                all_time: ProjectAllTime {
                    sessions: 3,
                    tool_calls: 37,
                    ..ProjectAllTime::default()
                },
            }],
            sessions: Vec::new(),
            week: WeekStats {
                days: vec!["2026-11-15".into()],
                hourly: vec![hourly],
            },
            phone: PhoneStats::default(),
            records: StatRecords::default(),
        })
    }

    fn subscribe(&self) -> broadcast::Receiver<StreamEvent> {
        self.events.subscribe()
    }

    async fn list_quests(&self) -> Result<QuestList> {
        Ok(QuestList {
            quests: vec![self.quest()?],
        })
    }

    /// Nothing starts in the demo: answers with the demo quest.
    async fn start_quest(&self, request: &StartQuestRequest) -> Result<StartedQuest> {
        if request.project != DEMO_PROJECT {
            return Err(ServiceError::ProjectNotFound);
        }
        let leader = self
            .list_agents()
            .await?
            .agents
            .into_iter()
            .find(|a| a.id == WORKER)
            .ok_or(ServiceError::AgentNotFound)?;
        Ok(StartedQuest {
            quest: self.quest()?,
            leader,
        })
    }

    async fn brief_ok(&self, quest: &str) -> Result<Quest> {
        if quest != DEMO_QUEST {
            return Err(ServiceError::QuestNotFound);
        }
        {
            let mut stage = self.quest_stage.lock().map_err(|_| poisoned())?;
            if *stage != QuestStage::Brief {
                return Err(ServiceError::WrongStage(
                    "the brief was already agreed".into(),
                ));
            }
            *stage = QuestStage::Underway;
        }
        let _ = self.events.send(StreamEvent::QuestsChanged);
        self.quest()
    }

    /// Nothing closes in the demo.
    async fn close_quest(&self, quest: &str) -> Result<()> {
        if quest != DEMO_QUEST {
            return Err(ServiceError::QuestNotFound);
        }
        Ok(())
    }

    async fn quest_tool(&self, _token: &str, _tool: QuestTool) -> Result<String> {
        Err(ServiceError::QuestNotFound)
    }

    fn quest_token_valid(&self, _token: &str) -> bool {
        false
    }
}

impl DemoService {
    fn quest(&self) -> Result<Quest> {
        let stage = *self.quest_stage.lock().map_err(|_| poisoned())?;
        let role = |name: &str, summary: &str, leads, agent: Option<&str>| QuestRole {
            name: name.into(),
            summary: summary.into(),
            leads,
            state: if agent.is_some() {
                RoleState::Live
            } else {
                RoleState::NotStarted
            },
            agent: agent.map(str::to_owned),
        };
        Ok(Quest {
            id: DEMO_QUEST.into(),
            project: DEMO_PROJECT.into(),
            goal: "Demo quest".into(),
            stage,
            line: (stage != QuestStage::Brief).then(|| "builder on the tests".into()),
            created_at: "2026-11-15T08:40:00Z".into(),
            brief_agreed_at: (stage != QuestStage::Brief).then(|| "2026-11-15T08:55:00Z".into()),
            closed_at: None,
            roles: vec![
                role(
                    "STRATEGIST",
                    "Leads: works out the brief and steers.",
                    true,
                    Some(WORKER),
                ),
                role(
                    "BUILDER",
                    "Builds what the brief describes.",
                    false,
                    Some(ASKER),
                ),
                role(
                    "REVIEWER",
                    "Reviews the work; changes no code.",
                    false,
                    None,
                ),
            ],
            stats: QuestStats {
                tool_calls: 84,
                worked_minutes: 27,
                waited_minutes: 2,
            },
        })
    }
}

fn poisoned() -> ServiceError {
    ServiceError::Upstream("demo state lock poisoned".into())
}
