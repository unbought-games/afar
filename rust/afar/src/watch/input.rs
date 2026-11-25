//! Ordered input for the currently authenticated desktop.
use super::deadline;
use std::{collections::VecDeque, io, sync::Mutex};
use tokio::{
    io::{AsyncWrite, AsyncWriteExt},
    sync::Notify,
};

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Input {
    Move(u16, u16),
    Button {
        x: u16,
        y: u16,
        button: u8,
        down: bool,
    },
    Scroll {
        x: u16,
        y: u16,
        direction: Wheel,
    },
    Key {
        keysym: u32,
        down: bool,
    },
    Release,
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Wheel {
    Up,
    Down,
    Left,
    Right,
}

impl Wheel {
    fn mask(self) -> u8 {
        match self {
            Self::Up => 8,
            Self::Down => 16,
            Self::Left => 32,
            Self::Right => 64,
        }
    }
}

pub fn text_keysym(scalar: char) -> Option<u32> {
    let value = u32::from(scalar);
    match value {
        9 => Some(0xff09),       // Tab
        10 | 13 => Some(0xff0d), // Return
        0x20..=0x7e | 0xa0..=0xff => Some(value),
        0x100.. => Some(0x01000000 | value),
        _ => None,
    }
}

#[derive(Default)]
struct Pending {
    events: VecDeque<Input>,
    generation: u64,
}

#[derive(Default)]
pub(super) struct Queue {
    pending: Mutex<Pending>,
    ready: Notify,
}

impl Queue {
    pub fn push(&self, event: Input) -> bool {
        let mut pending = self.pending.lock().unwrap();
        if event == Input::Release {
            pending.events.clear();
            pending.generation += 1;
        }
        let events = &mut pending.events;
        if matches!(event, Input::Move(..)) && matches!(events.back(), Some(Input::Move(..))) {
            events.pop_back();
        }
        if events.len() >= 1024 {
            return false;
        }
        events.push_back(event);
        self.ready.notify_one();
        true
    }

    #[cfg(test)]
    pub async fn next(&self) -> Input {
        self.next_event().await.1
    }

    pub fn current(&self, generation: u64) -> bool {
        self.pending.lock().unwrap().generation == generation
    }

    pub async fn next_event(&self) -> (u64, Input) {
        loop {
            {
                let mut pending = self.pending.lock().unwrap();
                if let Some(event) = pending.events.pop_front() {
                    return (pending.generation, event);
                }
            }
            self.ready.notified().await;
        }
    }
}

#[derive(Default)]
pub(super) struct Pressed {
    keys: Vec<u32>,
    buttons: u8,
    position: (u16, u16),
}

pub(super) trait InputSink {
    async fn pointer_event(&mut self, position: (u16, u16), mask: u8) -> io::Result<()>;
    async fn key_event(&mut self, keysym: u32, down: bool) -> io::Result<()>;
}

impl<W: AsyncWrite + Unpin> InputSink for W {
    async fn pointer_event(&mut self, (x, y): (u16, u16), buttons: u8) -> io::Result<()> {
        let [xh, xl] = x.to_be_bytes();
        let [yh, yl] = y.to_be_bytes();
        self.write_all(&[5, buttons, xh, xl, yh, yl]).await
    }
    async fn key_event(&mut self, keysym: u32, down: bool) -> io::Result<()> {
        let [a, b, c, d] = keysym.to_be_bytes();
        self.write_all(&[4, u8::from(down), 0, 0, a, b, c, d]).await
    }
}

impl InputSink for crate::apple::VideoSession {
    async fn pointer_event(&mut self, (x, y): (u16, u16), mask: u8) -> io::Result<()> {
        self.pointer(x, y, mask).await
    }
    async fn key_event(&mut self, keysym: u32, down: bool) -> io::Result<()> {
        self.key(keysym, down).await
    }
}

impl Pressed {
    fn remote_keysym(keysym: u32) -> u32 {
        // The Mac maps Command to Hyper and Option to Meta.
        match keysym {
            0xffeb | 0xffec => keysym + 2,
            0xffe9 | 0xffea => keysym - 2,
            other => other,
        }
    }
    pub async fn send(
        &mut self,
        writer: &mut impl InputSink,
        event: Input,
        size: (u16, u16),
    ) -> io::Result<()> {
        let clamp = |x: u16, y: u16| {
            (
                x.min(size.0.saturating_sub(1)),
                y.min(size.1.saturating_sub(1)),
            )
        };
        deadline(async {
            match event {
                Input::Move(x, y) => {
                    self.position = clamp(x, y);
                    writer.pointer_event(self.position, self.buttons).await?;
                }
                Input::Button { x, y, button, down } => {
                    self.position = clamp(x, y);
                    let bit = 1 << (button - 1);
                    if down {
                        self.buttons |= bit;
                    } else {
                        self.buttons &= !bit;
                    }
                    writer.pointer_event(self.position, self.buttons).await?;
                }
                Input::Scroll { x, y, direction } => {
                    self.position = clamp(x, y);
                    writer
                        .pointer_event(self.position, self.buttons | direction.mask())
                        .await?;
                    writer.pointer_event(self.position, self.buttons).await?;
                }
                Input::Key { keysym, down } => {
                    if down && !self.keys.contains(&keysym) {
                        if self.keys.len() >= 256 {
                            return Err(io::Error::other("Too many simultaneous keys."));
                        }
                        self.keys.push(keysym);
                    } else if !down {
                        self.keys.retain(|key| *key != keysym);
                    }
                    writer.key_event(Self::remote_keysym(keysym), down).await?;
                }
                Input::Release => {
                    while let Some(key) = self.keys.pop() {
                        writer.key_event(Self::remote_keysym(key), false).await?;
                    }
                    if self.buttons != 0 {
                        self.buttons = 0;
                        self.position = clamp(self.position.0, self.position.1);
                        writer.pointer_event(self.position, self.buttons).await?;
                    }
                }
            }
            Ok(())
        })
        .await
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn adjacent_moves_coalesce_but_do_not_cross_button_edges() {
        let queue = Queue::default();
        let press = Input::Button {
            x: 3,
            y: 4,
            button: 1,
            down: true,
        };
        for event in [
            Input::Move(1, 2),
            Input::Move(3, 4),
            press,
            Input::Move(5, 6),
        ] {
            assert!(queue.push(event));
        }
        assert!(queue.next().await == Input::Move(3, 4));
        assert!(queue.next().await == press);
        assert!(queue.next().await == Input::Move(5, 6));
    }

    #[tokio::test]
    async fn wheel_preserves_drag_and_release_unwinds_keys_and_buttons() {
        let mut pressed = Pressed::default();
        let mut bytes = Vec::new();
        let button = |button, down| Input::Button {
            x: 300,
            y: 8,
            button,
            down,
        };
        for event in [
            button(1, true),
            Input::Scroll {
                x: 300,
                y: 8,
                direction: Wheel::Up,
            },
            Input::Key {
                keysym: 0xffeb,
                down: true,
            },
            Input::Key {
                keysym: 0xffe9,
                down: true,
            },
            Input::Release,
        ] {
            pressed.send(&mut bytes, event, (240, 120)).await.unwrap();
        }
        assert_eq!(
            bytes,
            [
                5, 1, 0, 239, 0, 8, 5, 9, 0, 239, 0, 8, 5, 1, 0, 239, 0, 8, 4, 1, 0, 0, 0, 0, 0xff,
                0xed, 4, 1, 0, 0, 0, 0, 0xff, 0xe7, 4, 0, 0, 0, 0, 0, 0xff, 0xe7, 4, 0, 0, 0, 0, 0,
                0xff, 0xed, 5, 0, 0, 239, 0, 8
            ]
        );
    }
}
