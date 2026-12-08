//! What the app says about itself: its log on stdout, and, in a deploy with a
//! collector (`OTEL_EXPORTER_OTLP_ENDPOINT`), the same log and a trace of
//! every request sent there. The service's name and the rest of what marks
//! its telemetry come from `OTEL_SERVICE_NAME` and `OTEL_RESOURCE_ATTRIBUTES`.
use opentelemetry::trace::TracerProvider as _;
use opentelemetry_appender_tracing::layer::OpenTelemetryTracingBridge;
use opentelemetry_sdk::{logs::SdkLoggerProvider, trace::SdkTracerProvider};
use tracing::Level;
use tracing_subscriber::{filter::Targets, layer::SubscriberExt, util::SubscriberInitExt, Layer};

/// The telemetry while the app runs. `stop` sends what is still held.
pub struct Telemetry {
    traces: Option<SdkTracerProvider>,
    logs: Option<SdkLoggerProvider>,
}

/// Whether this process has a collector to send to.
fn collected() -> bool {
    std::env::var("OTEL_EXPORTER_OTLP_ENDPOINT").is_ok_and(|to| !to.is_empty())
        && std::env::var("OTEL_TRACES_EXPORTER").as_deref() != Ok("none")
}

/// Starts the log, and the sending when there is a collector. Once per
/// process, before it serves.
pub fn start() -> anyhow::Result<Telemetry> {
    // The sender's http client is built without a choice of crypto, and
    // refuses to start until the process makes one: ring, which the database
    // and mail connections already use. A second call changes nothing, so its
    // answer is not looked at.
    #[allow(deprecated)] // rustls now prefers aws-lc, a C library to build.
    let _ = rustls::crypto::ring::default_provider().install_default();
    // Info and up from everything; nothing from the crates that do the
    // sending, whose own lines would be sent in turn.
    let heard = || {
        Targets::new()
            .with_default(Level::INFO)
            .with_target("opentelemetry", Level::ERROR)
            .with_target("opentelemetry_sdk", Level::ERROR)
            .with_target("reqwest", Level::ERROR)
            .with_target("hyper_util", Level::ERROR)
    };
    let stdout = tracing_subscriber::fmt::layer().with_filter(heard());

    if !collected() {
        tracing_subscriber::registry().with(stdout).try_init()?;
        return Ok(Telemetry {
            traces: None,
            logs: None,
        });
    }

    let traces = SdkTracerProvider::builder()
        .with_batch_exporter(
            opentelemetry_otlp::SpanExporter::builder()
                .with_http()
                .build()?,
        )
        .build();
    let logs = SdkLoggerProvider::builder()
        .with_batch_exporter(
            opentelemetry_otlp::LogExporter::builder()
                .with_http()
                .build()?,
        )
        .build();

    tracing_subscriber::registry()
        .with(stdout)
        .with(
            tracing_opentelemetry::layer()
                .with_tracer(traces.tracer("__app__"))
                .with_filter(heard()),
        )
        .with(OpenTelemetryTracingBridge::new(&logs).with_filter(heard()))
        .try_init()?;

    Ok(Telemetry {
        traces: Some(traces),
        logs: Some(logs),
    })
}

impl Telemetry {
    /// Sends what is still held, as the process stops.
    pub fn stop(self) {
        if let Some(traces) = self.traces {
            let _ = traces.shutdown();
        }
        if let Some(logs) = self.logs {
            let _ = logs.shutdown();
        }
    }
}
