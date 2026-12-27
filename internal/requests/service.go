package requests

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"sync"
)

type tokenReader interface {
	ReadToken(context.Context, string) (json.RawMessage, error)
}

// Service owns asynchronous token requests and their in-memory results.
type Service struct {
	mu       sync.RWMutex
	requests map[string]queuedRequest
	reader   tokenReader
}

func NewService(reader tokenReader) *Service {
	return &Service{requests: make(map[string]queuedRequest), reader: reader}
}

func (s *Service) Start(providerName, user string) (string, error) {
	var id string
	for {
		var err error
		id, err = newID()
		if err != nil {
			return "", fmt.Errorf("generate request ID: %w", err)
		}
		s.mu.Lock()
		if _, exists := s.requests[id]; !exists {
			s.requests[id] = queuedRequest{ID: id, Status: StatusPending}
			s.mu.Unlock()
			break
		}
		s.mu.Unlock()
	}

	go func() {
		result, err := s.reader.ReadToken(context.Background(), providerName+"_"+user)
		s.mu.Lock()
		defer s.mu.Unlock()
		record := s.requests[id]
		if record.Status != StatusPending {
			return
		}
		if err != nil {
			record.Status = StatusFailed
			record.Err = err
		} else {
			record.Status = StatusCompleted
			record.Result = append(json.RawMessage(nil), result...)
		}
		s.requests[id] = record
	}()

	return id, nil
}

func (s *Service) Poll(id string) (PollResponse, bool) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	record, ok := s.requests[id]
	if !ok {
		return PollResponse{}, false
	}
	response := PollResponse{RequestID: record.ID, Status: record.Status}
	if record.Status == StatusCompleted {
		response.Result = append(json.RawMessage(nil), record.Result...)
	}
	return response, true
}

func newID() (string, error) {
	value := make([]byte, 32)
	if _, err := rand.Read(value); err != nil {
		return "", err
	}
	return base64.RawURLEncoding.EncodeToString(value), nil
}
