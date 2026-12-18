use alkemio_domain::{DomainResult, MatrixIdCodec, MediaVariant};
use serde::Deserialize;

use crate::http::MatrixHttp;
use crate::messaging::encode_seg;

#[derive(Deserialize)]
struct UploadResp {
    content_uri: String,
}

/// Authenticated media operations matching `alkem-io/server-go`:
/// - `POST /_matrix/media/v3/upload`
/// - `GET /_matrix/client/v1/media/download/{server}/{id}` (Bearer header required!)
/// - `GET /_matrix/client/v1/media/thumbnail/{server}/{id}?width=&height=&method=scale`
pub struct MediaOps<'a> {
    pub http: &'a MatrixHttp,
    pub codec: &'a MatrixIdCodec,
}

impl<'a> MediaOps<'a> {
    pub async fn upload(
        &self,
        filename: &str,
        content_type: &str,
        bytes: Vec<u8>,
    ) -> DomainResult<String> {
        self.upload_with_progress(
            filename,
            content_type,
            bytes,
            std::sync::Arc::new(|_, _| {}),
        )
        .await
    }

    pub async fn upload_with_progress(
        &self,
        filename: &str,
        content_type: &str,
        bytes: Vec<u8>,
        on_progress: std::sync::Arc<dyn Fn(u64, u64) + Send + Sync>,
    ) -> DomainResult<String> {
        let path = format!("/_matrix/media/v3/upload?filename={}", encode_seg(filename));
        let resp: UploadResp = self
            .http
            .post_bytes_with_progress(&path, content_type, bytes, on_progress)
            .await?;
        Ok(resp.content_uri)
    }

    pub async fn download(
        &self,
        mxc_uri: &str,
        variant: MediaVariant,
    ) -> DomainResult<(Vec<u8>, Option<String>)> {
        self.download_with_progress(mxc_uri, variant, |_, _| {})
            .await
    }

    pub async fn download_with_progress(
        &self,
        mxc_uri: &str,
        variant: MediaVariant,
        on_progress: impl FnMut(u64, Option<u64>) + Send,
    ) -> DomainResult<(Vec<u8>, Option<String>)> {
        let media_id = self.codec.parse_mxc(mxc_uri)?;
        let server = encode_seg(self.codec.server_name());
        let id_str = media_id.0.hyphenated().to_string();

        let path = match variant {
            MediaVariant::Original => {
                format!("/_matrix/client/v1/media/download/{server}/{id_str}")
            }
            MediaVariant::Thumbnail { width, height } => {
                format!(
                    "/_matrix/client/v1/media/thumbnail/{server}/{id_str}?width={width}&height={height}&method=scale"
                )
            }
        };

        self.http.get_bytes_with_progress(&path, on_progress).await
    }
}
