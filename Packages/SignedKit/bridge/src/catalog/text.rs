use package_words::{App, Prose, install as words};
use phone_install::{Text, TextContent, TextOf, TextPage, TextState};
use serde_json::{Value, json};

use crate::say::{Say, members, object, structs};

use super::views::fields;

const PAGE_LINES: usize = 200;

structs! {
    Prose { paragraphs }
}

#[derive(Default)]
pub(super) struct TextSlot {
    content: Option<Box<Text>>,
    page: Option<(u64, Value)>,
}

impl TextSlot {
    pub fn show(&mut self, text: Box<Text>) {
        self.content = Some(text);
    }

    pub fn refresh(&mut self, page: Option<&TextPage>, app: &App<'_>) -> bool {
        if self.content.as_ref().is_some_and(|text| {
            page.is_none_or(|page| page.id != text.id || page.state != TextState::Ready)
        }) {
            self.content = None;
        }
        let next = page.map(|page| (page.id.0, information(page, self.content.as_deref(), app)));
        let changed = self.page != next;
        self.page = next;
        changed
    }

    pub fn read(&self, id: u64, offset: usize) -> Option<Value> {
        let (held, information) = self.page.as_ref()?;
        if *held != id {
            return None;
        }
        let mut lines = self
            .content
            .iter()
            .flat_map(|text| match &text.content {
                TextContent::Source { text, .. } => vec![(None, text)],
                TextContent::Files(comparison) => comparison
                    .files
                    .iter()
                    .enumerate()
                    .filter_map(|(file, change)| Some((Some(file), change.lines.as_ref()?)))
                    .collect(),
            })
            .flat_map(|(file, prose)| prose.paragraphs.iter().map(move |line| (file, line)))
            .skip(offset);
        let batch: Vec<_> = lines
            .by_ref()
            .take(PAGE_LINES)
            .map(|(file, line)| {
                let line = line.say();
                fields!(file, line)
            })
            .collect();
        let next_offset = lines.next().map(|_| offset + batch.len());
        Some(
            json!({"id": id, "information": information, "lines": batch, "next_offset": next_offset}),
        )
    }
}

fn information(page: &TextPage, text: Option<&Text>, app: &App<'_>) -> Value {
    let around = words::Around {
        app,
        computer: &|_| None,
    };
    let words::TextSays {
        title,
        package,
        state,
        loaded,
        try_again,
        language,
        cut,
        files_title,
        files,
        used_by,
    } = words::text(page, text, &around);
    let kind = match page.of {
        TextOf::Source { .. } => "source",
        TextOf::Files { .. } => "files",
    };
    let files: Vec<_> = files
        .into_iter()
        .map(|one| {
            // The text question pages the original lines separately from the facts of each file.
            let words::FileSays {
                path,
                mark,
                before,
                after,
                lines,
                no_lines,
            } = one;
            let line_count = lines.map(|prose| prose.paragraphs.len());
            fields!(path, mark, before, after, line_count, no_lines)
        })
        .collect();
    let used_by = used_by.map(|words| {
        let words::UsedBySays {
            title,
            fonsos,
            show_all,
            note,
        } = words;
        let fonsos: Vec<_> = fonsos
            .into_iter()
            .map(|(id, name)| fields!(id, name))
            .collect();
        fields!(title, fonsos, show_all, note)
    });
    fields!(
        kind,
        title,
        package,
        state,
        loaded,
        try_again,
        language,
        cut,
        files_title,
        files,
        used_by
    )
}
